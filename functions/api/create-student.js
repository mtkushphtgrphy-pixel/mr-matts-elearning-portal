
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

  function fail(message, status, diagnostic = {}) {
    const details = typeof diagnostic === "string"
      ? diagnostic
      : JSON.stringify(diagnostic);

    return json({
      error: `${message} (HTTP ${status})`,
      details
    }, status);
  }

  try {
    // ==========================================
    // 1. CONFIGURATION
    // ==========================================

    const SUPABASE_URL = env.SUPABASE_URL?.replace(/\/+$/, "");
    const ANON_KEY = env.SUPABASE_ANON_KEY;
    const SERVICE_KEY = env.SUPABASE_SERVICE_ROLE_KEY;

    if (!SUPABASE_URL || !ANON_KEY || !SERVICE_KEY) {
      return json({
        error: "Missing Supabase environment variables."
      }, 500);
    }

    const adminHeaders = {
      apikey: SERVICE_KEY,
      Authorization: `Bearer ${SERVICE_KEY}`
    };

    // ==========================================
    // 2. AUTHENTICATE TEACHER
    // ==========================================

    const authorization = request.headers.get("Authorization");

    if (!authorization?.startsWith("Bearer ")) {
      return json({
        error: "Please sign in again."
      }, 401);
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
      return fail(
        "Teacher authentication failed",
        authResponse.status,
        await readResponse(authResponse)
      );
    }

    const authenticatedUser = await readResponse(authResponse);

    if (!authenticatedUser?.id) {
      return json({
        error: "Unable to identify teacher account."
      }, 401);
    }

    // ==========================================
    // 3. VERIFY TEACHER ROLE
    // ==========================================

    const teacherProfileResponse = await fetch(
      `${SUPABASE_URL}/rest/v1/profiles?id=eq.${encodeURIComponent(authenticatedUser.id)}&select=role`,
      {
        headers: {
          apikey: ANON_KEY,
          Authorization: `Bearer ${accessToken}`
        }
      }
    );

    if (!teacherProfileResponse.ok) {
      return fail(
        "Could not verify teacher permissions",
        teacherProfileResponse.status,
        await readResponse(teacherProfileResponse)
      );
    }

    const teacherProfiles = await readResponse(teacherProfileResponse);

    if (
      !Array.isArray(teacherProfiles) ||
      teacherProfiles.length === 0 ||
      teacherProfiles[0].role !== "teacher"
    ) {
      return json({
        error: "Only authorized teachers can create student accounts."
      }, 403);
    }

    // ==========================================
    // 4. READ STUDENT DETAILS
    // ==========================================

    let body;

    try {
      body = await request.json();
    } catch {
      return json({
        error: "Invalid request body."
      }, 400);
    }

    const username = String(body.username || "")
      .trim()
      .toLowerCase();

    const password = String(body.password || "");
    const displayName = String(body.display_name || "").trim();
    const grade = Number(body.grade);

    // ==========================================
    // 5. VALIDATION
    // ==========================================

    if (!/^[a-z0-9._-]{3,40}$/.test(username)) {
      return json({
        error: "Username must be 3–40 characters and contain only lowercase letters, numbers, dots, underscores or hyphens."
      }, 400);
    }

    if (username === "mrmatt") {
      return json({
        error: "This username is reserved."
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

    const email = `${username}@students.mrmatts-portal.invalid`;

    // ==========================================
    // 6. CHECK USERNAME AVAILABILITY
    // ==========================================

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
      return fail(
        "Could not check username availability",
        duplicateResponse.status,
        await readResponse(duplicateResponse)
      );
    }

    const duplicates = await readResponse(duplicateResponse);

    if (!Array.isArray(duplicates)) {
      return json({
        error: "Unexpected username lookup response.",
        details: JSON.stringify(duplicates)
      }, 500);
    }

    if (duplicates.length > 0) {
      return json({
        error: "Username already exists. Choose another."
      }, 409);
    }

    // ==========================================
    // 7. CREATE AUTHENTICATION USER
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
      return fail(
        "Could not create authentication account",
        createResponse.status,
        createdUser
      );
    }

    if (!createdUser?.id) {
      return json({
        error: "Supabase did not return a valid user ID.",
        details: JSON.stringify(createdUser)
      }, 500);
    }

    // ==========================================
    // 8. CREATE STUDENT PROFILE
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

      // Roll back the newly created Auth user.
      const rollbackResponse = await fetch(
        `${SUPABASE_URL}/auth/v1/admin/users/${createdUser.id}`,
        {
          method: "DELETE",
          headers: adminHeaders
        }
      );

      let rollbackDetails;

      if (rollbackResponse.ok) {
        rollbackDetails = "Authentication account successfully deleted.";
      } else {
        rollbackDetails = await readResponse(rollbackResponse);
        rollbackDetails = `Rollback failed: ${JSON.stringify(rollbackDetails)}`;
      }

      return json({
        error: `Could not create the student profile (HTTP ${profileInsert.status}).`,
        details: JSON.stringify(diagnostic),
        rollback: rollbackDetails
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
