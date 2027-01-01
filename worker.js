import * as api0 from "./functions/api/brain-dump-guide.js";
import * as api1 from "./functions/api/create-student.js";
import * as api2 from "./functions/api/delete-student.js";
import * as api3 from "./functions/api/event-design.js";
import * as api4 from "./functions/api/flashcards-generate.js";
import * as api5 from "./functions/api/generate-exam.js";
import * as api6 from "./functions/api/grade-answer.js";
import * as api7 from "./functions/api/grade-exam.js";
import * as api8 from "./functions/api/html-exam-finalize.js";
import * as api9 from "./functions/api/html-exam-grade.js";
import * as api10 from "./functions/api/html-exam-save.js";
import * as api11 from "./functions/api/html-exam-start.js";
import * as api12 from "./functions/api/mark-paper-grade.js";
import * as api13 from "./functions/api/mark-paper-start.js";
import * as api14 from "./functions/api/quiz-generate.js";
import * as api15 from "./functions/api/quiz-question-check.js";
import * as api16 from "./functions/api/student-quiz-delete.js";
import * as api17 from "./functions/api/student-quiz-generate.js";
import * as api18 from "./functions/api/student-ui-design.js";

const API_ROUTES = {
  "/api/brain-dump-guide": api0,
  "/api/create-student": api1,
  "/api/delete-student": api2,
  "/api/event-design": api3,
  "/api/flashcards-generate": api4,
  "/api/generate-exam": api5,
  "/api/grade-answer": api6,
  "/api/grade-exam": api7,
  "/api/html-exam-finalize": api8,
  "/api/html-exam-grade": api9,
  "/api/html-exam-save": api10,
  "/api/html-exam-start": api11,
  "/api/mark-paper-grade": api12,
  "/api/mark-paper-start": api13,
  "/api/quiz-generate": api14,
  "/api/quiz-question-check": api15,
  "/api/student-quiz-delete": api16,
  "/api/student-quiz-generate": api17,
  "/api/student-ui-design": api18,
};

function json(data, status = 200) {
  return new Response(JSON.stringify(data), {
    status,
    headers: { "Content-Type": "application/json", "Cache-Control": "no-store" }
  });
}

export default {
  async fetch(request, env, ctx) {
    const url = new URL(request.url);
    const pathname = url.pathname.replace(/\\/+$/, "") || "/";

    // Cloudflare Pages Functions are dispatched explicitly when running on Workers.
    const handler = API_ROUTES[pathname];
    if (handler) {
      if (request.method === "OPTIONS") {
        return new Response(null, {
          status: 204,
          headers: {
            "Allow": "POST, OPTIONS",
            "Access-Control-Allow-Origin": url.origin,
            "Access-Control-Allow-Methods": "POST, OPTIONS",
            "Access-Control-Allow-Headers": "Authorization, Content-Type",
            "Access-Control-Max-Age": "86400"
          }
        });
      }
      if (request.method !== "POST") {
        return json({ success: false, error: "Method not allowed." }, 405);
      }
      if (typeof handler.onRequestPost !== "function") {
        return json({ success: false, error: "This API endpoint is not configured." }, 501);
      }
      return handler.onRequestPost({ request, env, ctx, params: {} });
    }

    // Never publish server-side handlers, SQL migrations, or deployment configuration.
    if (pathname.startsWith("/functions/") || pathname.startsWith("/supabase/") || pathname.startsWith("/docs/") || pathname === "/worker.js" || pathname === "/wrangler.jsonc" || pathname === "/README.md") {
      return new Response("Not found", { status: 404 });
    }

    // Serve the existing HTML, CSS, JavaScript, and other static files.
    return env.ASSETS.fetch(request);
  }
};
