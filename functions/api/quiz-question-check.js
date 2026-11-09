function json(data, status = 200) {
  return new Response(JSON.stringify(data), {
    status,
    headers: { "Content-Type": "application/json", "Cache-Control": "no-store" }
  });
}

async function verifyTeacher(request, env) {
  const token = (request.headers.get("Authorization") || "").replace(/^Bearer\s+/i, "").trim();
  if (!token) throw new Error("Please sign in again.");
  const headers = { apikey: env.SUPABASE_ANON_KEY, Authorization: "Bearer " + token };
  const auth = await fetch(env.SUPABASE_URL + "/auth/v1/user", { headers });
  if (!auth.ok) throw new Error("Your session is invalid or expired.");
  const user = await auth.json();
  const profileResponse = await fetch(
    env.SUPABASE_URL + "/rest/v1/profiles?id=eq." + encodeURIComponent(user.id) + "&select=role",
    { headers }
  );
  if (!profileResponse.ok) throw new Error("Unable to verify teacher permissions.");
  const profiles = await profileResponse.json();
  if (!profiles?.[0] || profiles[0].role !== "teacher") throw new Error("Only teachers can save teacher quizzes.");
  return user;
}

function normalizeQuestion(value) {
  return String(value || "").normalize("NFKC").toLowerCase()
    .replace(/[^a-z0-9]+/g, " ").trim();
}

function tokens(value) {
  return new Set(normalizeQuestion(value).split(/\s+/).filter(token => token.length > 2));
}

function duplicateMatch(candidate, previous) {
  const normalized = normalizeQuestion(candidate);
  if (!normalized) return previous[0] || candidate;
  const candidateTokens = tokens(candidate);
  for (const oldPrompt of previous) {
    const oldNormalized = normalizeQuestion(oldPrompt);
    if (normalized === oldNormalized) return oldPrompt;
    const oldTokens = tokens(oldPrompt);
    // Shared subject vocabulary alone should not block a valid imported
    // source question. Keep exact matching strict and use a high bar for
    // near-duplicate warnings, consistent with the AI generation endpoint.
    if (candidateTokens.size < 9 || oldTokens.size < 9) continue;
    let shared = 0;
    for (const token of candidateTokens) if (oldTokens.has(token)) shared++;
    const union = candidateTokens.size + oldTokens.size - shared;
    const jaccard = union ? shared / union : 0;
    const containment = shared / Math.min(candidateTokens.size, oldTokens.size);
    if ((jaccard >= 0.90 && shared >= 10) ||
        (containment >= 0.97 && shared >= 12)) return oldPrompt;
  }
  return null;
}

async function loadExistingPrompts(env, excludeQuizId) {
  const prompts = [];
  const pageSize = 1000;
  const exclusion = excludeQuizId ? "&quiz_id=not.eq." + encodeURIComponent(excludeQuizId) : "";
  for (let offset = 0; offset < 100000; offset += pageSize) {
    const response = await fetch(
      env.SUPABASE_URL + "/rest/v1/quiz_questions?select=prompt&order=created_at.asc" + exclusion,
      {
        headers: {
          apikey: env.SUPABASE_SERVICE_ROLE_KEY,
          Authorization: "Bearer " + env.SUPABASE_SERVICE_ROLE_KEY,
          Range: offset + "-" + (offset + pageSize - 1)
        }
      }
    );
    if (!response.ok) throw new Error("Unable to check the shared question bank.");
    const rows = await response.json();
    if (!Array.isArray(rows) || !rows.length) break;
    prompts.push(...rows.map(row => row.prompt).filter(Boolean));
    if (rows.length < pageSize) break;
  }
  return prompts;
}

export async function onRequestPost({ request, env }) {
  try {
    if (!env.SUPABASE_URL || !env.SUPABASE_ANON_KEY || !env.SUPABASE_SERVICE_ROLE_KEY) {
      return json({ success: false, error: "Quiz uniqueness checking is not configured." }, 500);
    }
    await verifyTeacher(request, env);
    const body = await request.json();
    const prompts = Array.isArray(body.prompts) ? body.prompts.map(value => String(value || "").trim()) : [];
    const excludeQuizId = String(body.excludeQuizId || "").trim();
    if (!prompts.length || prompts.length > 30 || prompts.some(prompt => !prompt)) {
      return json({ success: false, error: "Provide between 1 and 30 complete quiz questions." }, 400);
    }
    if (excludeQuizId && !/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(excludeQuizId)) {
      return json({ success: false, error: "The quiz being edited is invalid." }, 400);
    }

    const existingPrompts = await loadExistingPrompts(env, excludeQuizId);
    const comparisonPool = [...existingPrompts];
    const duplicates = [];
    prompts.forEach((prompt, index) => {
      const matchedPrompt = duplicateMatch(prompt, comparisonPool);
      if (matchedPrompt) {
        duplicates.push({ questionNumber: index + 1, prompt, matchedPrompt });
      }
      comparisonPool.push(prompt);
    });

    return json({
      success: true,
      unique: duplicates.length === 0,
      duplicates: duplicates.slice(0, 10),
      checkedAgainst: existingPrompts.length
    });
  } catch (error) {
    console.error("Quiz uniqueness check failed:", error);
    return json({ success: false, error: error.message || "Could not check quiz question uniqueness." }, 400);
  }
}
