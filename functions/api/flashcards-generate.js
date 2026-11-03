function json(data, status = 200) {
  return new Response(JSON.stringify(data), {
    status,
    headers: { "Content-Type": "application/json", "Cache-Control": "no-store" }
  });
}

async function verifyStudent(request, env) {
  const authorization = request.headers.get("Authorization") || "";
  const token = authorization.startsWith("Bearer ")
    ? authorization.slice(7).trim()
    : authorization.trim();
  if (!token) throw new Error("Please sign in again.");

  // Support either Supabase's legacy anon key or its newer publishable key.
  let supabaseUrl = String(env.SUPABASE_URL || "");
  while (supabaseUrl.endsWith("/")) supabaseUrl = supabaseUrl.slice(0, -1);
  const publicKey = env.SUPABASE_PUBLISHABLE_KEY || env.SUPABASE_ANON_KEY;
  if (!supabaseUrl || !publicKey) throw new Error("Supabase authentication is not configured.");

  const headers = {
    apikey: publicKey,
    Authorization: `Bearer ${token}`
  };
  const userResponse = await fetch(`${supabaseUrl}/auth/v1/user`, { headers });
  if (!userResponse.ok) {
    const authError = await userResponse.json().catch(() => ({}));
    console.warn("Flashcard auth verification rejected the supplied token:", userResponse.status, authError.code || authError.error);
    throw new Error(userResponse.status === 401
      ? "Your sign-in session is invalid or expired. Please refresh the page and sign in again."
      : "Unable to verify your sign-in session. Please try again.");
  }
  const user = await userResponse.json();

  const profileResponse = await fetch(
    `${supabaseUrl}/rest/v1/profiles?id=eq.${encodeURIComponent(user.id)}&select=role,grade`,
    { headers }
  );
  if (!profileResponse.ok) throw new Error("Unable to verify your student profile.");
  const profiles = await profileResponse.json();
  if (!profiles.length || profiles[0].role !== "student") {
    throw new Error("Only signed-in students can generate flashcards.");
  }
  const grade = Number(profiles[0].grade);
  if (![9, 11].includes(grade)) throw new Error("Your student account does not have a valid grade.");
  return { user, grade };
}

function parseJSON(value) {
  if (value && typeof value === "object") return value;
  const cleaned = String(value || "")
    .replace(/<think>[\s\S]*?<\x2fthink>/gi, "")
    .replace(/```(?:json)?/gi, "")
    .trim();
  const start = cleaned.indexOf("{");
  if (start < 0) throw new Error("The AI could not produce structured flashcards. Please try again.");
  // Find the end of the first complete JSON object instead of assuming that
  // the final character in the model response is the closing brace.
  let depth = 0, inString = false, escaped = false;
  for (let i = start; i < cleaned.length; i++) {
    const ch = cleaned[i];
    if (inString) {
      if (escaped) escaped = false;
      else if (ch === "\\") escaped = true;
      else if (ch === '"') inString = false;
      continue;
    }
    if (ch === '"') inString = true;
    else if (ch === "{") depth++;
    else if (ch === "}" && --depth === 0) {
      try { return JSON.parse(cleaned.slice(start, i + 1)); }
      catch { throw new Error("The AI returned malformed flashcard data. Please try again."); }
    }
  }
  throw new Error("The AI response was incomplete. Please try again.");
}

export async function onRequestPost({ request, env }) {
  try {
    if (!env.AI) return json({ success: false, error: "Cloudflare Workers AI is not configured." }, 500);
    if (!env.SUPABASE_URL || !(env.SUPABASE_PUBLISHABLE_KEY || env.SUPABASE_ANON_KEY)) {
      return json({ success: false, error: "Supabase configuration is missing." }, 500);
    }

    const { grade: accountGrade } = await verifyStudent(request, env);
    const body = await request.json();
    const grade = Number(body.grade);
    const subject = String(body.subject || "").toLowerCase();
    const topic = String(body.topic || "").trim().slice(0, 140);
    const sourceText = String(body.sourceText || "").trim();
    const sourceTitle = String(body.sourceTitle || "").trim().slice(0, 180);
    const count = Math.min(30, Math.max(5, Number(body.count) || 10));
    const difficulty = ["foundations","upper-level","mastery"].includes(String(body.difficulty || "").toLowerCase())
      ? String(body.difficulty).toLowerCase()
      : "foundations";
    const expectedSubject = accountGrade === 9 ? "biology" : "chemistry";

    if (grade !== accountGrade || subject !== expectedSubject) {
      return json({ success: false, error: "The requested subject does not match your student account." }, 403);
    }
    if (!topic && sourceText.length < 100) {
      return json({ success: false, error: "Enter a topic or provide readable lesson content." }, 400);
    }
    if (sourceText.length > 55000) {
      return json({ success: false, error: "The lesson is too long. Please use a shorter section." }, 400);
    }

    const sourceInstruction = sourceText
      ? `Use ONLY the supplied lesson material for factual content. If the material does not contain enough information about the requested topic, make fewer cards rather than inventing facts. Lesson title: ${sourceTitle || "Uploaded lesson"}.`
      : "Use reliable, standard secondary-school subject knowledge. Keep the content appropriate to the student's grade.";

    const curriculumInstruction = grade === 11 && subject === "chemistry"
      ? "Target the International Baccalaureate Diploma Programme (IB DP) Chemistry standard. Use syllabus-level conceptual depth and IB command terms. Where relevant, include SL/HL distinctions only when supported by the lesson material; do not invent syllabus details."
      : "Target Cambridge IGCSE Biology (0610) standard for Grade 9, not generic lower-secondary biology. Use the precision, scope, command terms and structured-response expectations of IGCSE Biology. Test understanding of biological processes, application to unfamiliar organisms or situations, interpretation of tables/graphs/experimental results, variables and experimental design, and explanation using accurate biological terminology. Keep strictly within IGCSE-level content; do not drift into IB Diploma or A-level depth.";

    const prompt = `
Create exactly ${count} rigorous, exam-useful study flashcards for a Grade ${grade} ${subject} student.

CURRICULUM STANDARD:
${curriculumInstruction}

STUDENT REQUEST / TOPIC:
${topic || "Identify the main examinable concepts in the lesson."}

SOURCE RULE:
${sourceInstruction}
- When lesson material is supplied, stay faithful to it. You may reframe its ideas into demanding questions, but never add unsupported facts, data, equations or syllabus content.
- If the source is narrow, make fewer distinct conceptual variations rather than padding the deck with elementary recall or invented material.

FLASHCARD DIFFICULTY:
${difficulty === "foundations"
  ? (grade === 9
    ? "- FOUNDATIONS: remain at full Cambridge IGCSE Biology standard. Definitions may appear, but embed them in explanation, comparison, application or interpretation. At least 70% of cards must require IGCSE-style application, analysis or interpretation of biological evidence; include experimental variables, graph/table interpretation and unfamiliar contexts where the topic supports them. Never reduce the deck to simple vocabulary recall."
    : "- FOUNDATIONS: still meet the relevant IB DP Chemistry standard. Test precise definitions in context, distinctions, explanations of mechanisms, structure-property relationships and interpretation of representations. Do not make this a vocabulary-only deck.")
  : difficulty === "upper-level"
    ? "- UPPER-LEVEL: use IB/IGCSE-style command terms such as explain, compare, distinguish, deduce, predict, calculate and determine. Prioritise application to new examples, cause-and-effect, interpreting data/representations and multi-step reasoning. At least 70% of cards must require application or analysis, not simple recall."
    : "- MASTERY: target demanding IB DP-style analysis and synthesis. Connect concepts across the topic and, where justified, across related chemistry topics; analyse unfamiliar scenarios, predict outcomes from multiple principles, interpret experimental/data evidence, evaluate limitations and justify conclusions. Use HL-level depth only where the source supports it. At least 80% of cards must require application, analysis or evaluation."}

ASSESSMENT-QUALITY REQUIREMENTS:
- Build a balanced deck of distinct, examinable prompts: conceptual explanation, compare/contrast, application to unfamiliar contexts, cause-and-effect, data or graph interpretation, experimental reasoning, and calculations where relevant.
- For chemistry, test particle-level explanations, equations, trends, quantitative relationships, units, assumptions and links between macroscopic observations and microscopic models when relevant to the topic.
- Include calculation cards only when the topic/source supports them. Give all necessary numerical data and units on the front; show a concise method, working and final unit on the back.
- Use IB command terms accurately. A "why" question must require a causal explanation; "deduce" must require a conclusion from supplied evidence; "evaluate" must require a reasoned judgement with criteria or limitations.
- Avoid questions answerable by repeating a single phrase when the concept can be tested through reasoning.
- Each card tests one focused learning outcome. Avoid duplicate questions, trivia, vague prompts and multi-part essay questions.
- Answers must be scientifically precise and sufficiently explanatory to earn marks, but compact enough for a flashcard (normally 1–3 sentences; include key reasoning, not just the final claim).
- Keep each front and back ideally under 180 characters; never exceed 300 characters.
- Preserve symbols, equations, significant figures, units and important qualifiers.
- Do not include markdown, numbering or labels such as "Front:" and "Back:" inside the fields.
- Return exactly ${count} cards with a deliberate mix of question styles appropriate to the selected difficulty.

Return valid JSON only:
{
  "title": "Short descriptive deck title",
  "cards": [
    { "front": "Exam-style question or prompt", "back": "Accurate answer with essential reasoning" }
  ]
}

${sourceText ? `LESSON MATERIAL:\n${sourceText}` : ""}
`;

    const result = await env.AI.run("@cf/meta/llama-3.3-70b-instruct-fp8-fast", {
      messages: [
        { role: "system", content: "You are an expert IB/IGCSE science educator and assessment writer. Create rigorous, accurate, curriculum-aligned flashcards that test understanding and transfer, not just memorisation. Follow the supplied difficulty and source constraints exactly. Return valid JSON only." },
        { role: "user", content: prompt }
      ],
      // JSON mode prevents natural-language preambles and markdown fences
      // from breaking the flashcard parser, especially for topic-only requests.
      response_format: { type: "json_object" },
      max_tokens: Math.min(7000, 250 + count * 220),
      temperature: 0.2
    });

    const parsed = parseJSON(result?.response ?? result);
    if (!Array.isArray(parsed.cards)) throw new Error("The AI did not return a valid flashcard list.");
    const cards = parsed.cards.slice(0, count).map(card => ({
      front: String(card?.front || "").trim().slice(0, 300),
      back: String(card?.back || "").trim().slice(0, 300)
    })).filter(card => card.front && card.back);

    if (cards.length < Math.min(5, count)) {
      throw new Error("The AI returned too few usable cards. Try a more specific topic or lesson.");
    }

    return json({
      success: true,
      title: String(parsed.title || topic || sourceTitle || "Study flashcards").trim().slice(0, 100),
      cards,
      difficulty,
      generatedCount: cards.length,
      source: "cloudflare-workers-ai"
    });
  } catch (error) {
    console.error("Flashcard generation error:", error);
    return json({ success: false, error: error.message || "Flashcard generation failed." }, 400);
  }
}
