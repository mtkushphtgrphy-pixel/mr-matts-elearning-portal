function json(data, status = 200) {
  return new Response(JSON.stringify(data), {
    status,
    headers: { "Content-Type": "application/json", "Cache-Control": "no-store" }
  });
}

async function rest(env, path, options = {}) {
  const response = await fetch(env.SUPABASE_URL + path, {
    ...options,
    headers: {
      apikey: env.SUPABASE_SERVICE_ROLE_KEY,
      Authorization: "Bearer " + env.SUPABASE_SERVICE_ROLE_KEY,
      "Content-Type": "application/json",
      ...(options.headers || {})
    }
  });
  const body = await response.text();
  let data = null;
  try { data = body ? JSON.parse(body) : null; } catch { data = body; }
  if (!response.ok) throw new Error(data?.message || data?.details || "The quiz could not be deleted.");
  return data;
}

async function authenticate(request, env) {
  const token = (request.headers.get("Authorization") || "").replace(/^Bearer\s+/i, "").trim();
  if (!token) throw new Error("Please sign in again.");
  const response = await fetch(env.SUPABASE_URL + "/auth/v1/user", {
    headers: { apikey: env.SUPABASE_ANON_KEY, Authorization: "Bearer " + token }
  });
  if (!response.ok) throw new Error("Your sign-in session is invalid or expired.");
  const user = await response.json();
  const profiles = await rest(env, "/rest/v1/profiles?id=eq." + encodeURIComponent(user.id) + "&select=id,role");
  if (!profiles?.[0] || profiles[0].role !== "student") throw new Error("Only students can delete their own generated quizzes.");
  return user;
}

export async function onRequestPost({ request, env }) {
  try {
    if (!env.SUPABASE_URL || !env.SUPABASE_ANON_KEY || !env.SUPABASE_SERVICE_ROLE_KEY) {
      return json({ success: false, error: "Quiz deletion is not configured." }, 500);
    }
    const user = await authenticate(request, env);
    const body = await request.json();
    const quizId = String(body.quizId || "").trim();
    if (!quizId) return json({ success: false, error: "Choose a quiz to delete." }, 400);

    const quizzes = await rest(env,
      "/rest/v1/quizzes?id=eq." + encodeURIComponent(quizId) +
      "&created_by=eq." + encodeURIComponent(user.id) +
      "&is_student_generated=eq.true&select=id,subject,topic,grade"
    );
    const quiz = quizzes?.[0];
    if (!quiz) return json({ success: false, error: "This quiz is not yours or is no longer available." }, 404);

    const topic = String(quiz.topic || "").trim();
    const subject = String(quiz.subject || "").trim();

    // Remove the question-result events that contribute to topic mastery,
    // then delete this quiz's attempt and Need to Review records.
    await rest(env, "/rest/v1/student_question_result_events?quiz_id=eq." + encodeURIComponent(quizId) +
      "&student_id=eq." + encodeURIComponent(user.id), { method: "DELETE" });
    await rest(env, "/rest/v1/quiz_attempts?quiz_id=eq." + encodeURIComponent(quizId) +
      "&user_id=eq." + encodeURIComponent(user.id), { method: "DELETE" });
    await rest(env, "/rest/v1/student_mistakes?quiz_id=eq." + encodeURIComponent(quizId) +
      "&student_id=eq." + encodeURIComponent(user.id), { method: "DELETE" });

    // Rebuild this topic's mastery from the remaining question-result events.
    // This removes only progress earned from the deleted quiz and preserves
    // progress from other quizzes on the same topic.
    if (topic && subject) {
      const remainingEvents = await rest(env,
        "/rest/v1/student_question_result_events?student_id=eq." + encodeURIComponent(user.id) +
        "&subject=eq." + encodeURIComponent(subject) +
        "&topic=eq." + encodeURIComponent(topic) +
        "&select=is_correct,created_at&order=created_at.asc"
      );
      const events = remainingEvents || [];
      if (!events.length) {
        await rest(env, "/rest/v1/student_topic_mastery?student_id=eq." + encodeURIComponent(user.id) +
          "&subject=eq." + encodeURIComponent(subject) +
          "&topic=eq." + encodeURIComponent(topic), { method: "DELETE" });
      } else {
        const attempted = events.length;
        const correct = events.filter(event => event.is_correct === true).length;
        const percent = Math.round((correct / attempted) * 10000) / 100;
        const lastPractisedAt = events[events.length - 1].created_at || new Date().toISOString();
        await rest(env, "/rest/v1/student_topic_mastery?student_id=eq." + encodeURIComponent(user.id) +
          "&subject=eq." + encodeURIComponent(subject) +
          "&topic=eq." + encodeURIComponent(topic), {
            method: "PATCH",
            headers: { Prefer: "return=minimal" },
            body: JSON.stringify({
              questions_attempted: attempted,
              questions_correct: correct,
              mastery_percent: percent,
              last_practised_at: lastPractisedAt,
              mastered_at: percent >= 80 && attempted >= 5 ? lastPractisedAt : null,
              updated_at: new Date().toISOString()
            })
          });
      }
    }

    await rest(env, "/rest/v1/quiz_source_metadata?quiz_id=eq." + encodeURIComponent(quizId), { method: "DELETE" });
    await rest(env, "/rest/v1/quiz_answer_keys?content_id=eq." + encodeURIComponent(quizId), { method: "DELETE" });
    await rest(env, "/rest/v1/quiz_questions?quiz_id=eq." + encodeURIComponent(quizId), { method: "DELETE" });
    await rest(env, "/rest/v1/quizzes?id=eq." + encodeURIComponent(quizId), { method: "DELETE" });
    await rest(env, "/rest/v1/learning_content?id=eq." + encodeURIComponent(quizId), { method: "DELETE" });

    return json({ success: true, deletedQuizId: quizId });
  } catch (error) {
    console.error("Student quiz deletion failed:", error);
    return json({ success: false, error: error.message || "The quiz could not be deleted." }, 400);
  }
}
