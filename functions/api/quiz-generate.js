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

async function loadGlobalQuestionPrompts(env) {
  const prompts = [];
  const pageSize = 1000;
  for (let offset = 0; offset < 100000; offset += pageSize) {
    const response = await fetch(
      `${env.SUPABASE_URL}/rest/v1/quiz_questions?select=prompt&order=created_at.asc`,
      {
        headers: {
          apikey: env.SUPABASE_SERVICE_ROLE_KEY,
          Authorization: `Bearer ${env.SUPABASE_SERVICE_ROLE_KEY}`,
          Range: `${offset}-${offset + pageSize - 1}`
        }
      }
    );
    if (!response.ok) throw new Error("Unable to check the shared quiz question bank.");
    const rows = await response.json();
    if (!Array.isArray(rows) || rows.length === 0) break;
    prompts.push(...rows.map(row => row.prompt).filter(Boolean));
    if (rows.length < pageSize) break;
  }
  return prompts;
}

function normalizeQuestion(value) {
  return String(value || "").normalize("NFKC").toLowerCase()
    .replace(/[^a-z0-9]+/g, " ").trim();
}

function questionTokens(value) {
  return new Set(normalizeQuestion(value).split(/\s+/).filter(token => token.length > 2));
}

function isNearDuplicate(candidate, previousPrompts) {
  const normalized = normalizeQuestion(candidate);
  if (!normalized) return true;
  const candidateTokens = questionTokens(candidate);
  for (const previous of previousPrompts) {
    const oldNormalized = normalizeQuestion(previous);
    if (normalized === oldNormalized) return true;

    // Lexical similarity is only a warning signal. The former 0.72 Jaccard /
    // 0.88 containment thresholds rejected many valid questions that shared
    // ordinary scientific vocabulary. Use a much higher bar and require
    // substantial shared content before rejecting a candidate.
    const oldTokens = questionTokens(previous);
    if (candidateTokens.size < 9 || oldTokens.size < 9) continue;
    let shared = 0;
    for (const token of candidateTokens) if (oldTokens.has(token)) shared++;
    const union = candidateTokens.size + oldTokens.size - shared;
    const jaccard = union ? shared / union : 0;
    const containment = shared / Math.min(candidateTokens.size, oldTokens.size);
    if ((jaccard >= 0.90 && shared >= 10) ||
        (containment >= 0.97 && shared >= 12)) return true;
  }
  return false;
}

function selectRelevantExclusions(candidateQuestions, previousPrompts, limit = 45) {
  const candidateText = normalizeQuestion(candidateQuestions.join(" "));
  const targetTokens = questionTokens(candidateText);
  return previousPrompts
    .map(prompt => {
      const tokens = questionTokens(prompt);
      let overlap = 0;
      for (const token of tokens) if (targetTokens.has(token)) overlap++;
      const score = overlap / Math.max(1, Math.min(tokens.size, targetTokens.size));
      return { prompt, score };
    })
    .sort((a, b) => b.score - a.score)
    .slice(0, limit)
    .map(item => item.prompt);
}

function repairJSONStringEscapes(input) {
  // Repair invalid backslash escapes emitted inside JSON strings by the AI.
  // Valid JSON escapes are preserved; a literal backslash is doubled.
  let output = "";
  let inString = false;

  for (let i = 0; i < input.length; i++) {
    const char = input[i];

    if (!inString) {
      output += char;
      if (char === '"') inString = true;
      continue;
    }

    if (char === '"') {
      output += char;
      inString = false;
      continue;
    }

    if (char === "\\") {
      const next = input[i + 1];
      if (next === '"' || next === "\\" || next === "/" ||
          next === "b" || next === "f" || next === "n" ||
          next === "r" || next === "t") {
        output += char + next;
        i++;
        continue;
      }
      if (next === "u" && /^[0-9a-fA-F]{4}$/.test(input.slice(i + 2, i + 6))) {
        output += input.slice(i, i + 6);
        i += 5;
        continue;
      }
      output += "\\\\";
      continue;
    }

    // Raw control characters are not allowed inside JSON strings.
    const code = char.charCodeAt(0);
    if (code < 0x20) {
      output += code === 0x0a ? "\n" :
                code === 0x0d ? "\\r" :
                code === 0x09 ? "\\t" :
                "\\u" + code.toString(16).padStart(4, "0");
      continue;
    }

    output += char;
  }

  return output;
}

function extractJSON(response) {
  const cleaned = String(response || "")
    .replace(/^\uFEFF/, "")
    .replace(/```json/gi, "")
    .replace(/```/g, "")
    .trim();

  const start = cleaned.indexOf("{");
  if (start === -1) {
    throw new Error("The AI returned an invalid response without a JSON object. Please try again.");
  }

  // Find the matching outer brace without being confused by braces in strings.
  let depth = 0;
  let inString = false;
  let escaped = false;
  let end = -1;

  for (let i = start; i < cleaned.length; i++) {
    const char = cleaned[i];
    if (inString) {
      if (escaped) escaped = false;
      else if (char === "\\") escaped = true;
      else if (char === '"') inString = false;
      continue;
    }
    if (char === '"') inString = true;
    else if (char === "{") depth++;
    else if (char === "}" && --depth === 0) {
      end = i;
      break;
    }
  }

  if (end === -1) {
    throw new Error("The AI returned incomplete JSON. Please try generating the quiz again.");
  }

  const jsonText = cleaned.slice(start, end + 1);
  try {
    return JSON.parse(jsonText);
  } catch (firstError) {
    try {
      return JSON.parse(repairJSONStringEscapes(jsonText));
    } catch (repairError) {
      console.error("AI quiz JSON parsing failed:", {
        originalError: firstError.message,
        repairedError: repairError.message
      });
      throw new Error("The AI generated malformed quiz data that could not be repaired. Please generate the quiz again.");
    }
  }
}

export async function onRequestPost({ request, env }) {
  try {
    if (!env.AI) {
      return json({ error: "Cloudflare Workers AI is not configured." }, 500);
    }

    if (!env.SUPABASE_URL || !env.SUPABASE_ANON_KEY || !env.SUPABASE_SERVICE_ROLE_KEY) {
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
    const allowedTypes = ["mcq", "true_false", "short_answer"];

    // Extraction-first pass: if the PDF already contains assessment questions,
    // preserve those questions instead of inventing a replacement set.
    const extractionPrompt = `
You are extracting an existing assessment from a PDF's selectable text.
Determine whether the document contains actual numbered or clearly presented student questions (not lesson objectives, examples, discussion prompts, or headings).
If it does, extract EVERY complete question in the order shown. Do not create, paraphrase, simplify, or omit questions.
Preserve original wording, sub-parts, numerical data, units, answer choices and marks as closely as possible.
For each question return:
- type: "mcq" only when the source provides multiple-choice options; "true_false" only when the source explicitly asks true/false; otherwise "short_answer".
- question: complete question text, including subparts.
- options: exact options in source order (empty array if none).
- answer: copy the exact answer/key if printed. If no key is printed, solve the question and provide the correct answer only when confident; otherwise leave it empty.
- accepted_answers: copy source alternatives, or add valid alternatives for a solved short-answer question when appropriate.
- explanation: copy source working if present; otherwise provide concise verified working/explanation when you can solve it.
- marks: printed marks if available, otherwise 1.
- confidence: 0 to 1 based on extraction certainty.
- needs_review: true if text, options, answer, or layout is unclear, incomplete, or if you supplied an answer that was not printed in the source.
Never change the original question to make it easier or more answerable. If no actual assessment questions exist, return has_existing_questions=false and an empty questions array.
Return JSON only:
{"has_existing_questions":true,"questions":[{"type":"mcq","question":"...","options":["..."],"answer":"","accepted_answers":[],"explanation":"","marks":1,"confidence":0.9,"needs_review":true}]}

SOURCE PDF TEXT:
${text}
`;
    const extractionResult = await env.AI.run(
      "@cf/meta/llama-3.3-70b-instruct-fp8-fast",
      {
        messages: [
          { role: "system", content: "You are a careful assessment-document extractor. Fidelity is more important than rewriting. Return valid JSON only." },
          { role: "user", content: extractionPrompt }
        ],
        max_tokens: 6144,
        temperature: 0.05
      }
    );
    const extractedAssessment = extractJSON(extractionResult.response);
    if (extractedAssessment.has_existing_questions === true &&
        Array.isArray(extractedAssessment.questions) &&
        extractedAssessment.questions.length) {
      const sourceQuestions = extractedAssessment.questions
        .filter(q => q && typeof q.question === "string" && q.question.trim())
        .map(q => {
          const type = allowedTypes.includes(q.type) ? q.type : "short_answer";
          const sourceOptions = Array.isArray(q.options) ? q.options.map(option => String(option)) : [];
          const answer = String(q.answer ?? "").trim();
          const validMcq = type !== "mcq" || sourceOptions.length === 4;
          const preserveOptionsInPrompt = type === "mcq" && !validMcq && sourceOptions.length > 0;
          const questionText = q.question.trim() + (preserveOptionsInPrompt
            ? "\n" + sourceOptions.map((option, index) =>
                String.fromCharCode(65 + index) + ". " + option
              ).join("\n")
            : "");
          return {
            type: validMcq ? type : "short_answer",
            question: questionText,
            options: validMcq && type === "mcq" ? sourceOptions : [],
            answer,
            accepted_answers: Array.isArray(q.accepted_answers) ? q.accepted_answers : [],
            explanation: String(q.explanation ?? ""),
            hints: "",
            marking_criteria: [],
            marks: Math.max(1, Number(q.marks) || 1),
            confidence: Math.min(1, Math.max(0, Number(q.confidence) || 0)),
            needs_review: Boolean(q.needs_review) || !answer || !validMcq
          };
        });
      if (!sourceQuestions.length) {
        throw new Error("The PDF appears to contain questions, but none could be extracted reliably. Please use a clearer PDF.");
      }
      if (sourceQuestions.length > 30) {
        throw new Error("The PDF contains " + sourceQuestions.length + " questions. The teacher quiz editor currently supports up to 30 questions per quiz; no questions were omitted or saved.");
      }
      return json({
        success: true,
        questions: sourceQuestions,
        generatedCount: sourceQuestions.length,
        sourceQuestionCount: sourceQuestions.length,
        sourceQuestionsExtracted: true,
        source: "cloudflare-workers-ai-pdf-extraction"
      });
    }


    // Generate in smaller batches so a 30-question request does not exceed
    // the model's output-token budget or get truncated halfway through JSON.
    const batchSize = 10;
    const curriculum = String(grade) === "11"
      ? "IB Diploma Programme Chemistry at Grade 11 level. Stay within IB Chemistry requirements and expected prior knowledge. The supplied PDF is the topic anchor, not the only permitted source: questions may test directly connected IB concepts, prerequisite ideas, applications and unfamiliar contexts, but every question must remain clearly relevant to the stated lesson topic."
      : "Cambridge IGCSE Biology (0610) at Grade 9 level. Stay within the IGCSE Biology syllabus and expected prior knowledge. The supplied PDF is the topic anchor, not the only permitted source: questions may test directly connected IGCSE concepts, prerequisite ideas, applications and unfamiliar contexts, but every question must remain clearly relevant to the stated lesson topic.";
    const promptForBatch = (batchCount, batchNumber, totalBatches, excludedQuestions = []) => `
You are an expert secondary-school examiner and assessment designer.

Create exactly ${batchCount} high-quality, ORIGINAL assessment questions.

This is batch ${batchNumber} of ${totalBatches}. Every question must test a distinct knowledge target, conceptual relationship, application, calculation pathway or reasoning task. No two questions in this batch may test the same underlying learning outcome.

CURRICULUM:
${curriculum}

CONTEXT:
Title: ${title || "Educational assessment"}
Subject: ${subject}
Grade: ${grade}
Topic: ${topic || "Determine from source"}
Difficulty: ${difficulty || "Mixed"}

REQUIREMENTS:
- Keep every question clearly related to the supplied PDF topic and within the curriculum stated above.
- You may go slightly beyond the exact facts printed in the PDF when making a relevant connection to another syllabus concept, prerequisite, application or unfamiliar context.
- Do not drift into material outside the stated curriculum or require obscure unsupported facts.
- Test understanding, application, analysis, evaluation and scientific reasoning.
- Do not copy or lightly paraphrase any question in the exclusion list.
- Changing only names, numbers, wording or scenario details does NOT make a repeated knowledge target unique.
- Use unfamiliar contexts and new data where useful.
- Every question must be self-contained, clear and unambiguous.
- Include a balanced variety of question types.
- MCQs must have exactly four plausible options and one correct answer.
- True/false questions must have an unambiguous answer.
- Short answers should have clear marking criteria.
- Include correct answers and explanations.
- Assign marks to every question.
- Flag questions that require teacher verification.

ALREADY USED QUESTIONS — DO NOT REPEAT, PARAPHRASE OR TEST THE SAME UNDERLYING TASK:
${excludedQuestions.slice(-180).map((question, index) => (index + 1) + ". " + String(question).slice(0, 420)).join("\n") || "None"}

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

    const questions = [];
    const previousPrompts = await loadGlobalQuestionPrompts(env);

    for (let offset = 0; offset < count; offset += batchSize) {
      const batchCount = Math.min(batchSize, count - offset);
      const batchNumber = Math.floor(offset / batchSize) + 1;
      const totalBatches = Math.ceil(count / batchSize);
      let acceptedBatch = null;

      // Regenerate a batch if it contains a duplicate of any existing teacher
      // or student question, or repeats another question in this same quiz.
      for (let attempt = 0; attempt < 6 && !acceptedBatch; attempt++) {
        const exclusions = [
          ...selectRelevantExclusions(
            [title || topic || subject, subject, topic || "", text.slice(0, 3000), ...questions.map(question => question.question)],
            previousPrompts,
            45
          ),
          ...questions.map(question => question.question)
        ];
        const prompt = promptForBatch(batchCount, batchNumber, totalBatches, exclusions);
        const result = await env.AI.run(
          "@cf/meta/llama-3.3-70b-instruct-fp8-fast",
          {
            messages: [
              {
                role: "system",
                content: "You generate accurate, curriculum-aligned and genuinely original assessments. Check every proposed question against the supplied exclusion list. Return valid JSON only and do not omit requested questions."
              },
              { role: "user", content: prompt }
            ],
            max_tokens: 4096,
            temperature: Math.min(0.65, 0.35 + attempt * 0.06)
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
            accepted_answers: Array.isArray(q.accepted_answers) ? q.accepted_answers : [],
            explanation: String(q.explanation ?? ""),
            hints: String(q.hints ?? ""),
            marking_criteria: Array.isArray(q.marking_criteria) ? q.marking_criteria : [],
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

        const comparisonPool = [...previousPrompts, ...questions.map(question => question.question)];
        const duplicateQuestions = [];
        for (let i = 0; i < batchQuestions.length; i++) {
          const promptText = batchQuestions[i].question;
          if (isNearDuplicate(promptText, comparisonPool) ||
              batchQuestions.slice(0, i).some(question => isNearDuplicate(promptText, [question.question]))) {
            duplicateQuestions.push(promptText);
          }
        }
        if (!duplicateQuestions.length) acceptedBatch = batchQuestions;
      }

      // Last-resort recovery: if a multi-question batch keeps repeating
      // itself, ask the model for one question at a time. This avoids throwing
      // away otherwise usable questions because of one duplicate candidate.
      if (!acceptedBatch) {
        const individuallyGenerated = [];
        for (let slot = 0; slot < batchCount; slot++) {
          let uniqueQuestion = null;
          for (let attempt = 0; attempt < 5 && !uniqueQuestion; attempt++) {
            const exclusions = [
              ...selectRelevantExclusions(
                [title || topic || subject, subject, topic || "", text.slice(0, 3000),
                 ...questions.map(question => question.question),
                 ...individuallyGenerated.map(question => question.question)],
                previousPrompts,
                45
              ),
              ...questions.map(question => question.question),
              ...individuallyGenerated.map(question => question.question)
            ];
            const result = await env.AI.run(
              "@cf/meta/llama-3.3-70b-instruct-fp8-fast",
              {
                messages: [
                  {
                    role: "system",
                    content: "Create exactly one original, curriculum-aligned assessment question. Avoid every item in the exclusion list and choose a different concept or reasoning pathway. Return valid JSON only."
                  },
                  {
                    role: "user",
                    content: promptForBatch(
                      1,
                      batchNumber,
                      totalBatches,
                      exclusions
                    )
                  }
                ],
                max_tokens: 1400,
                temperature: Math.min(0.75, 0.45 + attempt * 0.07)
              }
            );
            const parsed = extractJSON(result.response);
            const raw = Array.isArray(parsed.questions) ? parsed.questions[0] : null;
            if (!raw || !allowedTypes.includes(raw.type) ||
                typeof raw.question !== "string" || !raw.question.trim()) continue;
            const candidate = {
              type: raw.type,
              question: raw.question.trim(),
              options: Array.isArray(raw.options) ? raw.options : [],
              answer: String(raw.answer ?? ""),
              accepted_answers: Array.isArray(raw.accepted_answers) ? raw.accepted_answers : [],
              explanation: String(raw.explanation ?? ""),
              hints: String(raw.hints ?? ""),
              marking_criteria: Array.isArray(raw.marking_criteria) ? raw.marking_criteria : [],
              marks: Math.max(1, Number(raw.marks) || 1),
              confidence: Math.min(1, Math.max(0, Number(raw.confidence) || 0)),
              needs_review: Boolean(raw.needs_review)
            };
            const comparisonPool = [
              ...previousPrompts,
              ...questions.map(question => question.question),
              ...individuallyGenerated.map(question => question.question)
            ];
            if (!isNearDuplicate(candidate.question, comparisonPool)) {
              uniqueQuestion = candidate;
            }
          }
          if (!uniqueQuestion) break;
          individuallyGenerated.push(uniqueQuestion);
        }
        if (individuallyGenerated.length === batchCount) {
          acceptedBatch = individuallyGenerated;
        }
      }

      if (!acceptedBatch) {
        throw new Error(
          "The AI service could not produce enough distinct questions after batch and individual retries. Please try again in a moment; no incomplete quiz was returned."
        );
      }

      questions.push(...acceptedBatch);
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
