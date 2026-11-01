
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

  function errorResponse(message, status, details = {}) {
    return json({
      error: message,
      details
    }, status);
  }

  try {
    // 1. CONFIGURATION

    const SUPABASE_URL = env.SUPABASE_URL?.replace(/\/+$/, "");
    const ANON_KEY = env.SUPABASE_ANON_KEY;
    const SERVICE_KEY = env.SUPABASE_SERVICE_ROLE_KEY;

    if (!SUPABASE_URL || !ANON_KEY || !SERVICE_KEY) {
      return errorResponse("Missing Supabase configuration.", 500);
    }

    const adminHeaders = {
      apikey: SERVICE_KEY,
      Authorization: `Bearer ${SERVICE_KEY}`
    };

    // 2. AUTHENTICATION

    const authorization = request.headers.get("Authorization");

    if (!authorization?.startsWith("Bearer ")) {
      return errorResponse("Please sign in again.", 401);
    }

    const accessToken = authorization.slice(7);

    const authResponse = await fetch(
      `${SUPABASE_URL}/auth/v1/user`,
      {
        headers: {
          apikey: ANON_KEY,
          Authorization: `Bearer ${accessToken}`
        }
      }
    );

    if (!authResponse.ok) {
      return errorResponse(
        "Teacher authentication failed.",
        authResponse.status,
        await readResponse(authResponse)
      );
    }

    const teacher = await readResponse(authResponse);

    if (!teacher?.id) {
      return errorResponse("Could not identify teacher.", 401);
    }

    // 3. VERIFY TEACHER ROLE

    const teacherResponse = await fetch(
      `${SUPABASE_URL}/rest/v1/profiles?id=eq.${encodeURIComponent(teacher.id)}&select=role`,
      {
        headers: {
          apikey: ANON_KEY,
          Authorization: `Bearer ${accessToken}`
        }
      }
    );

    if (!teacherResponse.ok) {
      return errorResponse(
        "Could not verify teacher permissions.",
        teacherResponse.status,
        await readResponse(teacherResponse)
      );
    }

    const teacherProfiles = await readResponse(teacherResponse);

    if (
      !Array.isArray(teacherProfiles) ||
      teacherProfiles.length === 0 ||
      teacherProfiles[0].role !== "teacher"
    ) {
      return errorResponse("Only teachers can create accounts.", 403);
    }

    // 4. READ STUDENT DETAILS

    let body;

    try {
      body = await request.json();
    } catch {
      return errorResponse("Invalid request data.", 400);
    }

    const username = String(body.username || "").trim().toLowerCase();
    const password = String(body.password || "");
    const displayName = String(body.display_name || "").trim();
    const grade = Number(body.grade);

    // 5. VALIDATE

    if (!/^[a-z0-9._-]{3,40}$/.test(username)) {
      return errorResponse("Invalid username format.", 400);
    }

    if (username === "mrmatt") {
      return errorResponse("This username is reserved.", 400);
    }

    if (password.length < 8 || password.length > 128) {
      return errorResponse("Password must be 8–128 characters.", 400);
    }

    if (!displayName || displayName.length > 80) {
      return errorResponse("Invalid student name.", 400);
    }

    if (![9, 11].includes(grade)) {
      return errorResponse("Only Grade 9 and Grade 11 are supported.", 400);
    }

    const email = `${username}@students.mrmatts-portal.invalid`;

    // 6. CHECK EXISTING USERNAME

    const duplicateResponse = await fetch(
      `${SUPABASE_URL}/rest/v1/profiles?username=eq.${encodeURIComponent(username)}&select=id`,
      { headers: adminHeaders }
    );

    if (!duplicateResponse.ok) {
      return errorResponse(
        "Could not check username availability.",
        duplicateResponse.status,
        await readResponse(duplicateResponse)
      );
    }

    const duplicates = await readResponse(duplicateResponse);

    if (duplicates.length > 0) {
      return errorResponse(
        "Username already exists. Choose another.",
        409
      );
    }

    // 7. CREATE AUTH USER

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
      return errorResponse(
        "Could not create authentication account.",
        createResponse.status,
        createdUser
      );
    }

    if (!createdUser?.id) {
      return errorResponse(
        "Invalid authentication response.",
        500,
        createdUser
      );
    }

    // 8. INSERT PROFILE

    const profileInsert = await fetch(
      `${SUPABASE_URL}/rest/v1/profiles`,
      {
        method: "POST",
        headers: {
          ...adminHeaders,
          "Content-Type": "application/json",
          Prefer: "return=representation"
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

      // Delete the Auth account if profile insertion fails.
      const rollbackResponse = await fetch(
        `${SUPABASE_URL}/auth/v1/admin/users/${createdUser.id}`,
        {
          method: "DELETE",
          headers: adminHeaders
        }
      );

      const rollback = rollbackResponse.ok
        ? "Authentication account deleted successfully."
        : await readResponse(rollbackResponse);

      return errorResponse(
        `Student profile insertion failed (HTTP ${profileInsert.status}).`,
        500,
        {
          database_error: diagnostic,
          rollback
        }
      );
    }

    // 9. SUCCESS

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
    return errorResponse(
      "Unexpected server error.",
      500,
      { message: error?.message || String(error) }
    );
  }
}
