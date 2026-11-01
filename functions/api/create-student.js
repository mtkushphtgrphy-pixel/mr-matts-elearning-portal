
export async function onRequestPost({ request, env }) {
  const json = (data, status = 200) =>
    new Response(JSON.stringify(data), {
      status,
      headers: {
        "Content-Type": "application/json",
        "Cache-Control": "no-store"
      }
    });

  // Safely read Supabase responses, whether JSON or plain text.
  async function readResponse(response) {
    const raw = await response.text();

    try {
      return raw ? JSON.parse(raw) : {};
    } catch {
      return { message: raw };
    }
  }

  // Include the real diagnostic in the error shown to the teacher.
  function failure(message, status, diagnostic) {
    const detail = diagnostic
      ? typeof diagnostic === "string"
        ? diagnostic
        : JSON.stringify(diagnostic)
      : "No additional details provided.";

    return json({
      error: `${message} (HTTP ${status})`,
      details: detail
    }, status);
  }

  try {
    // ------------------------------------------
    // 1. SERVER CONFIGURATION
    // ------------------------------------------

    const SUPABASE_URL = env.SUPABASE_URL?.replace(/\/+$/, "");
    const SUPABASE_ANON_KEY = env.SUPABASE_ANON_KEY;
    const SUPABASE_SERVICE_ROLE_KEY = env.SUPABASE_SERVICE_ROLE_KEY;

    if (
      !SUPABASE_URL ||
      !SUPABASE_ANON_KEY ||
      !SUPABASE_SERVICE_ROLE_KEY
    ) {
      return json({
        error: "Server configuration is incomplete.",
        details: "Check SUPABASE_URL, SUPABASE_ANON_KEY and SUPABASE_SERVICE_ROLE_KEY in Cloudflare."
      }, 500);
    }

    // Administrative requests must only happen server-side.
    const adminHeaders = {
      apikey: SUPABASE_SERVICE_ROLE_KEY,
      Authorization: `Bearer ${SUPABASE_SERVICE_ROLE_KEY}`
    };

    // ------------------------------------------
    // 2. VERIFY TEACHER LOGIN
    // ------------------------------------------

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
      const diagnostic = await readResponse(authResponse);

      return failure(
        "Your login session is invalid or expired.",
        authResponse.status,
        diagnostic
      );
    }

    const authenticatedUser = await readResponse(authResponse);

    if (!authenticatedUser?.id) {
      return json({
        error: "Could not identify your authenticated account."
      }, 401);
    }

    // ------------------------------------------
    // 3. VERIFY TEACHER ROLE
    // ------------------------------------------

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
      const diagnostic = await readResponse(profileResponse);

      return failure(
        "Could not verify teacher permissions.",
        profileResponse.status,
        diagnostic
      );
    }

    const profiles = await readResponse(profileResponse);

    if (!Array.isArray(profiles) || profiles.length === 0) {
      return json({
        error: "Your account has no portal profile.",
        details: "Check that your teacher account exists in public.profiles."
      }, 403);
    }

    if (profiles[0].role !== "teacher") {
      return json({
        error: "Only teachers can create student accounts."
      }, 403);
    }

    // ------------------------------------------
    // 4. READ REQUEST DATA
    // ------------------------------------------

    let body;

    try {
      body = await request.json();
    } catch {
      return json({
        error: "Invalid request data."
      }, 400);
    }

    const username = String(body.username || "")
      .trim()
      .toLowerCase();

    const password = String(body.password || "");
    const displayName = String(body.display_name || "").trim();
    const grade = Number(body.grade);

    // ------------------------------------------
    // 5. VALIDATE STUDENT DETAILS
    // ------------------------------------------

    if (!/^[a-z0-9._-]{3,40}$/.test(username)) {
      return json({
        error: "Username must be 3–40 characters and use only lowercase letters, numbers, dots, underscores or hyphens."
      }, 400);
    }

    if (username === "mrmatt") {
      return json({
        error: "That username is reserved for the teacher account."
      }, 400);
    }

    if (password.length < 8 || password.length > 128) {
      return json({
        error: "Password must contain 8–128 characters."
      }, 400);
    }

    if (!displayName || displayName.length > 80) {
      return json({
        error: "Enter a valid student name (maximum 80 characters)."
      }, 400);
    }

    if (![9, 11].includes(grade)) {
      return json({
        error: "Students can only be assigned to Grade 9 or Grade 11."
      }, 400);
    }

    // ------------------------------------------
    // 6. GENERATE INTERNAL EMAIL
    // ------------------------------------------

    const email = `${username}@students.mrmatts-portal.invalid`;

    // ------------------------------------------
    // 7. CHECK USERNAME AVAILABILITY
    // ------------------------------------------

    const duplicateResponse = await fetch(
      `${SUPABASE_URL}/rest/v1/profiles?username=eq.${encodeURIComponent(username)}&select=id`,
      {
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
        error: "Supabase returned an unexpected response while checking the username.",
        details: JSON.stringify(duplicates)
      }, 500);
    }

    if (duplicates.length > 0) {
      return json({
        error: "That username is already taken. Please choose another."
      }, 409);
    }

    // ------------------------------------------
    // 8. CREATE SUPABASE AUTH USER
    // ------------------------------------------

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
        createdUser.msg ||
          createdUser.message ||
          createdUser.error_description ||
          "Could not create the student authentication account.",
        createResponse.status,
        createdUser
      );
    }

    if (!createdUser?.id) {
      return json({
        error: "Supabase returned an unexpected authentication response.",
        details: JSON.stringify(createdUser)
      }, 500);
    }

    // ------------------------------------------
    // 9. CREATE STUDENT PROFILE
    // ------------------------------------------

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

      // Roll back the Auth account if profile creation fails.
      const rollbackResponse = await fetch(
        `${SUPABASE_URL}/auth/v1/admin/users/${createdUser.id}`,
        {
          method: "DELETE",
          headers: adminHeaders
        }
      );

      const rollbackDiagnostic = rollbackResponse.ok
        ? "Authentication account successfully rolled back."
        : `WARNING: Authentication rollback failed (HTTP ${rollbackResponse.status}).`;

      return json({
        error: "The student profile could not be created.",
        details: diagnostic,
        rollback: rollbackDiagnostic
      }, 500);
    }

    // ------------------------------------------
    // 10. SUCCESS
    // ------------------------------------------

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
      error: "An unexpected server error occurred.",
      details: error?.message || String(error)
    }, 500);
  }
}
