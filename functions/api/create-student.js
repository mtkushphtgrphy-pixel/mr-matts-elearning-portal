
export async function onRequestPost({ request, env }) {
  const json = (data, status = 200) =>
    new Response(JSON.stringify(data), {
      status,
      headers: {
        "Content-Type": "application/json",
        "Cache-Control": "no-store"
      }
    });

  async function readResponse(response) {
    const raw = await response.text();

    try {
      return raw ? JSON.parse(raw) : {};
    } catch {
      return { message: raw };
    }
  }

  function diagnosticText(data) {
    if (typeof data === "string") return data;

    return JSON.stringify(data);
  }

  function failure(message, status, diagnostic) {
    const detail = diagnosticText(diagnostic);

    return json({
      error: `${message} (HTTP ${status}) — ${detail}`,
      details: detail,
      status
    }, status);
  }

  try {
    // ==========================================
    // 1. ENVIRONMENT CONFIGURATION
    // ==========================================

    const SUPABASE_URL = env.SUPABASE_URL?.replace(/\/+$/, "");
    const SUPABASE_ANON_KEY = env.SUPABASE_ANON_KEY;
    const SUPABASE_SERVICE_ROLE_KEY =
      env.SUPABASE_SERVICE_ROLE_KEY;

    if (
      !SUPABASE_URL ||
      !SUPABASE_ANON_KEY ||
      !SUPABASE_SERVICE_ROLE_KEY
    ) {
      return json({
        error: "Server configuration is incomplete.",
        details: "Check the three Supabase environment variables in Cloudflare."
      }, 500);
    }

    // Server-side administrative headers.
    const adminHeaders = {
      apikey: SUPABASE_SERVICE_ROLE_KEY,
      Authorization: `Bearer ${SUPABASE_SERVICE_ROLE_KEY}`
    };

    // ==========================================
    // 2. VERIFY TEACHER AUTHENTICATION
    // ==========================================

    const authorization = request.headers.get("Authorization");

    if (!authorization?.startsWith("Bearer ")) {
      return json({
        error: "Authentication required. Please sign in again."
      }, 401);
    }

    const accessToken = authorization.slice(7);

    const authResponse = await fetch(
      `${SUPABASE_URL}/auth/v1/user`,
      {
        headers: {
          apikey: SUPABASE_ANON_KEY,
          Authorization: `Bearer ${accessToken}`
        }
      }
    );

    if (!authResponse.ok) {
      return failure(
        "Teacher authentication failed.",
        authResponse.status,
        await readResponse(authResponse)
      );
    }

    const authenticatedUser = await readResponse(authResponse);

    if (!authenticatedUser?.id) {
      return json({
        error: "Unable to identify the logged-in teacher."
      }, 401);
    }

    // ==========================================
    // 3. VERIFY TEACHER PROFILE
    // ==========================================

    const profileResponse = await fetch(
      `${SUPABASE_URL}/rest/v1/profiles?id=eq.${encodeURIComponent(authenticatedUser.id)}&select=role`,
      {
        headers: {
          apikey: SUPABASE_ANON_KEY,
          Authorization: `Bearer ${accessToken}`
        }
      }
    );

    if (!profileResponse.ok) {
      return failure(
        "Could not verify teacher permissions.",
        profileResponse.status,
        await readResponse(profileResponse)
      );
    }

    const profiles = await readResponse(profileResponse);

    if (!Array.isArray(profiles) || profiles.length === 0) {
      return json({
        error: "Teacher profile not found.",
        details: "The authenticated account does not have a matching public.profiles record."
      }, 403);
    }

    if (profiles[0].role !== "teacher") {
      return json({
        error: "Only teachers can create student accounts."
      }, 403);
    }

    // ==========================================
    // 4. READ REQUEST BODY
    // ==========================================

    let body;

    try {
      body = await request.json();
    } catch {
      return json({
        error: "Invalid JSON request."
      }, 400);
    }

    const username = String(body.username || "")
      .trim()
      .toLowerCase();

    const password = String(body.password || "");
    const displayName = String(body.display_name || "").trim();
    const grade = Number(body.grade);

    // ==========================================
    // 5. VALIDATE INPUT
    // ==========================================

    if (!/^[a-z0-9._-]{3,40}$/.test(username)) {
      return json({
        error: "Username must be 3–40 characters and contain only lowercase letters, numbers, dots, underscores or hyphens."
      }, 400);
    }

    if (username === "mrmatt") {
      return json({
        error: "This username is reserved for the teacher."
      }, 400);
    }

    if (password.length < 8 || password.length > 128) {
      return json({
        error: "Password must be between 8 and 128 characters."
      }, 400);
    }

    if (!displayName || displayName.length > 80) {
      return json({
        error: "Student name is required and must not exceed 80 characters."
      }, 400);
    }

    if (![9, 11].includes(grade)) {
      return json({
        error: "Only Grade 9 and Grade 11 are supported."
      }, 400);
    }

    const email =
      `${username}@students.mrmatts-portal.invalid`;

    // ==========================================
    // 6. CHECK USERNAME AVAILABILITY
    // ==========================================

    const duplicateURL =
      `${SUPABASE_URL}/rest/v1/profiles` +
      `?username=eq.${encodeURIComponent(username)}` +
      `&select=id`;

    const duplicateResponse = await fetch(
      duplicateURL,
      {
        method: "GET",
        headers: {
          ...adminHeaders,
          Accept: "application/json"
        }
      }
    );

    if (!duplicateResponse.ok) {
      const diagnostic = await readResponse(duplicateResponse);

      return failure(
        "Could not check username availability.",
        duplicateResponse.status,
        diagnostic
      );
    }

    const duplicates = await readResponse(duplicateResponse);

    if (!Array.isArray(duplicates)) {
      return json({
        error: "Unexpected response from username lookup.",
        details: diagnosticText(duplicates)
      }, 500);
    }

    if (duplicates.length > 0) {
      return json({
        error: "That username is already taken. Choose another username."
      }, 409);
    }

    // ==========================================
    // 7. CREATE AUTH USER
    // ==========================================

    const createResponse = await fetch(
      `${SUPABASE_URL}/auth/v1/admin/users`,
      {
        method: "POST",
        headers: {
          ...adminHeaders,
          "Content-Type": "application/json"
        },
        body: JSON.stringify({
          email,
          password,
          email_confirm: true,
          user_metadata: {
            username,
            display_name: displayName,
            grade
          }
        })
      }
    );

    const createdUser = await readResponse(createResponse);

    if (!createResponse.ok) {
      return failure(
        "Could not create the authentication account.",
        createResponse.status,
        createdUser
      );
    }

    if (!createdUser?.id) {
      return json({
        error: "Supabase did not return a valid student ID.",
        details: diagnosticText(createdUser)
      }, 500);
    }

    // ==========================================
    // 8. INSERT STUDENT PROFILE
    // ==========================================

    const profileInsert = await fetch(
      `${SUPABASE_URL}/rest/v1/profiles`,
      {
        method: "POST",
        headers: {
          ...adminHeaders,
          "Content-Type": "application/json",
          Prefer: "return=minimal"
        },
        body: JSON.stringify({
          id: createdUser.id,
          username,
          display_name: displayName,
          role: "student",
          grade
        })
      }
    );

    if (!profileInsert.ok) {
      const diagnostic = await readResponse(profileInsert);

      // Roll back Auth user to avoid orphaned accounts.
      const rollbackResponse = await fetch(
        `${SUPABASE_URL}/auth/v1/admin/users/${createdUser.id}`,
        {
          method: "DELETE",
          headers: adminHeaders
        }
      );

      const rollbackMessage = rollbackResponse.ok
        ? "Authentication account rolled back successfully."
        : `Authentication rollback failed: HTTP ${rollbackResponse.status}.`;

      return json({
        error: "Could not create the student profile.",
        details: diagnosticText(diagnostic),
        rollback: rollbackMessage
      }, 500);
    }

    // ==========================================
    // 9. SUCCESS
    // ==========================================

    return json({
      success: true,
      message: "Student account created successfully.",
      student: {
        id: createdUser.id,
        username,
        display_name: displayName,
        grade
      }
    }, 201);

  } catch (error) {
    return json({
      error: "Unexpected server error.",
      details: error?.message || String(error)
    }, 500);
  }
}
