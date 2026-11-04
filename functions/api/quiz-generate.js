function json(data, status = 200) {
  return new Response(JSON.stringify(data), {
    status,
    headers: {
      "Content-Type": "application/json",
      "Cache-Control": "no-store"
    }
  });
}

async function verifyTeacher(request, env) {
  const authHeader = request.headers.get("Authorization") || "";
  const token = authHeader.replace(/^Bearer\s+/i, "");

  if (!token) {
    throw new Error("Please sign in again.");
  }

  const headers = {
    apikey: env.SUPABASE_ANON_KEY,
    Authorization: `Bearer ${token}`
  };

  const userResponse = await fetch(
    `${env.SUPABASE_URL}/auth/v1/user`,
    { headers }
  );

  if (!userResponse.ok) {
    throw new Error("Your session is invalid or expired.");
  }

  const user = await userResponse.json();

  const profileResponse = await fetch(
    `${env.SUPABASE_URL}/rest/v1/profiles?id=eq.${encodeURIComponent(user.id)}&select=role`,
    { headers }
  );

  if (!profileResponse.ok) {
    throw new Error("Unable to verify teacher permissions.");
  }

  const profiles = await profileResponse.json();

  if (!profiles.length || profiles[0].role !== "teacher") {
    throw new Error("Only teachers can generate quizzes.");
  }

  return user;
}

function extractJSON(response) {
  const cleaned = String(response || "")
    .replace(/```json/gi, "")
    .replace(/```/g, "")
    .trim();

  const start = cleaned.indexOf("{");
  const end = cleaned.lastIndexOf("}");

  if (start === -1 || end === -1) {
    throw new Error("The AI returned an invalid response. Please try again.");
  }

  return JSON.parse(cleaned.slice(start, end + 1));
}

export async function onRequestPost({ request, env }) {
  try {
    if (!env.AI) {
      return json({ error: "Cloudflare Workers AI is not configured." }, 500);
    }

    if (!env.SUPABASE_URL || !env.SUPABASE_ANON_KEY) {
      return json({ error: "Supabase configuration is missing." }, 500);
    }

    await verifyTeacher(request, env);

    const body = await request.json();

    const {
      text,
      title,
      subject,
      grade,
      topic,
      difficulty,
      questionCount
    } = body;

    if (typeof text !== "string" || text.trim().length < 300) {
      return json({
        error: "Not enough readable text was extracted. This PDF may be scanned or image-only."
      }, 400);
    }

    if (text.length > 70000) {
      return json({
        error: "This PDF contains too much text. Please split it into smaller sections."
      }, 400);
    }

    if (!["biology", "chemistry"].includes(subject)) {
      return json({ error: "Invalid subject." }, 400);
    }

    if (!["9", "11"].includes(String(grade))) {
      return json({ error: "Invalid grade." }, 400);
    }

    const count = Math.min(
      30,
      Math.max(5, Number(questionCount) || 10)
    );

    // Generate in smaller batches so a 30-question request does not exceed
    // the model's output-token budget or get truncated halfway through JSON.
    const batchSize = 10;
    const promptForBatch = (batchCount, batchNumber, totalBatches) => `
You are an expert secondary-school teacher and assessment designer.

Create exactly ${batchCount} high-quality assessment questions using ONLY
the supplied educational source material.

This is batch ${batchNumber} of ${totalBatches}. Make these questions
distinct from one another and focus on different concepts where possible.

CONTEXT:
Title: ${title || "Educational assessment"}
Subject: ${subject}
Grade: ${grade}
Topic: ${topic || "Determine from source"}
Difficulty: ${difficulty || "Mixed"}

REQUIREMENTS:
- Questions must be appropriate for Grade ${grade}.
- Test understanding, application, analysis and reasoning.
- Avoid vague or ambiguous questions.
- Do not invent facts that are not supported by the source.
- Include a balanced variety of question types.
- MCQs must have exactly four plausible options.
- True/false questions must have an unambiguous answer.
- Short answers should have clear marking criteria.
- Include correct answers and explanations.
- Assign marks to every question.
- Flag questions that require teacher verification.

ALLOWED TYPES:
mcq, true_false, short_answer

The database currently supports only these three question types. Do not generate fill-in-the-blank or numerical question types.

SOURCE MATERIAL:
${text}

Return valid JSON only, in this structure:

{
  "questions": [
    {
      "type": "mcq",
      "question": "Question text",
      "options": ["A", "B", "C", "D"],
      "answer": "Correct answer",
      "accepted_answers": [],
      "explanation": "Explanation",
      "hints": "Optional hint",
      "marking_criteria": [],
      "marks": 1,
      "confidence": 0.95,
      "needs_review": false
    }
  ]
}
`;

    const allowedTypes = ["mcq", "true_false", "short_answer"];
    const questions = [];

    for (let offset = 0; offset < count; offset += batchSize) {
      const batchCount = Math.min(batchSize, count - offset);
      const batchNumber = Math.floor(offset / batchSize) + 1;
      const totalBatches = Math.ceil(count / batchSize);
      const prompt = promptForBatch(batchCount, batchNumber, totalBatches);

      // Each smaller response stays comfortably within the model output limit.
      const result = await env.AI.run(
        "@cf/meta/llama-3.3-70b-instruct-fp8-fast",
        {
          messages: [
            {
              role: "system",
              content: "You generate accurate educational assessments. Return valid JSON only. Do not omit requested questions."
            },
            { role: "user", content: prompt }
          ],
          max_tokens: 4096,
          temperature: 0.2
        }
      );

      const parsed = extractJSON(result.response);
      if (!Array.isArray(parsed.questions)) {
        throw new Error("The AI returned an invalid question list in batch " + batchNumber + ".");
      }

      const batchQuestions = parsed.questions
        .filter(q =>
          q &&
          allowedTypes.includes(q.type) &&
          typeof q.question === "string" &&
          q.question.trim()
        )
        .map(q => ({
        type: q.type,
        question: q.question.trim(),
        options: Array.isArray(q.options) ? q.options : [],
        answer: String(q.answer ?? ""),
        accepted_answers: Array.isArray(q.accepted_answers)
          ? q.accepted_answers
          : [],
        explanation: String(q.explanation ?? ""),
        hints: String(q.hints ?? ""),
        marking_criteria: Array.isArray(q.marking_criteria)
          ? q.marking_criteria
          : [],
        marks: Math.max(1, Number(q.marks) || 1),
        confidence: Math.min(1, Math.max(0, Number(q.confidence) || 0)),
        needs_review: Boolean(q.needs_review)
        }));

      if (batchQuestions.length !== batchCount) {
        throw new Error(
          "The AI generated " + batchQuestions.length + " of " + batchCount +
          " questions in batch " + batchNumber +
          ". No incomplete quiz was saved; please try generating again."
        );
      }

      questions.push(...batchQuestions);
    }

    if (questions.length !== count) {
      throw new Error("The AI generated " + questions.length + " of " + count + " requested questions. Please try again.");
    }

    return json({
      success: true,
      questions,
      generatedCount: questions.length,
      source: "cloudflare-workers-ai"
    });

  } catch (error) {
    console.error("Quiz generation error:", error);

    return json({
      success: false,
      error: error.message || "Quiz generation failed."
    }, 400);
  }
}
