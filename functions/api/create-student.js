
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

  async function rollbackUser(userId, adminHeaders, URL) {
    const response = await fetch(
      `${URL}/auth/v1/admin/users/${encodeURIComponent(userId)}`,
      {
        method: "DELETE",
        headers: adminHeaders
      }
    );

    return response.ok
      ? "Authentication account deleted successfully."
      : await readResponse(response);
  }

  try {
    // 1. CONFIGURATION

    const URL = env.SUPABASE_URL?.replace(/\/+$/, "");
    const ANON = env.SUPABASE_ANON_KEY;
    const SERVICE = env.SUPABASE_SERVICE_ROLE_KEY;

    if (!URL || !ANON || !SERVICE) {
      return json({
        error: "Missing Supabase environment variables."
      }, 500);
    }

    const adminHeaders = {
      apikey: SERVICE,
      Authorization: `Bearer ${SERVICE}`
    };

    // 2. VERIFY TEACHER SESSION

    const authorization = request.headers.get("Authorization");

    if (!authorization?.startsWith("Bearer ")) {
      return json({
        error: "Please sign in again."
      }, 401);
    }

    const token = authorization.slice(7);

    const authResponse = await fetch(`${URL}/auth/v1/user`, {
      headers: {
        apikey: ANON,
        Authorization: `Bearer ${token}`
      }
    });

    if (!authResponse.ok) {
      return json({
        error: "Teacher authentication failed.",
        details: await readResponse(authResponse)
      }, authResponse.status);
    }

    const teacher = await readResponse(authResponse);

    if (!teacher?.id) {
      return json({
        error: "Could not identify teacher."
      }, 401);
    }

    // 3. VERIFY TEACHER ROLE

    const teacherResponse = await fetch(
      `${URL}/rest/v1/profiles?id=eq.${encodeURIComponent(teacher.id)}&select=role`,
      {
        headers: {
          apikey: ANON,
          Authorization: `Bearer ${token}`
        }
      }
    );

    if (!teacherResponse.ok) {
      return json({
        error: "Could not verify teacher permissions.",
        details: await readResponse(teacherResponse)
      }, teacherResponse.status);
    }

    const teacherProfiles = await readResponse(teacherResponse);

    if (
      !Array.isArray(teacherProfiles) ||
      teacherProfiles.length === 0 ||
      teacherProfiles[0].role !== "teacher"
    ) {
      return json({
        error: "Only teachers can create student accounts."
      }, 403);
    }

    // 4. READ REQUEST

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

    // 5. VALIDATION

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
        error: "Student name is required (maximum 80 characters)."
      }, 400);
    }

    if (![9, 11].includes(grade)) {
      return json({
        error: "Only Grade 9 and Grade 11 are supported."
      }, 400);
    }

    const email = `${username}@students.mrmatts-portal.invalid`;

    // 6. CHECK USERNAME

    const duplicateResponse = await fetch(
      `${URL}/rest/v1/profiles?username=eq.${encodeURIComponent(username)}&select=id`,
      {
        headers: adminHeaders
      }
    );

    if (!duplicateResponse.ok) {
      const diagnostic = await readResponse(duplicateResponse);

      return json({
        error: `USERNAME CHECK FAILED: HTTP ${duplicateResponse.status} — ${JSON.stringify(diagnostic)}`
      }, 500);
    }

    const duplicates = await readResponse(duplicateResponse);

    if (!Array.isArray(duplicates)) {
      return json({
        error: "Unexpected username lookup response.",
        details: duplicates
      }, 500);
    }

    if (duplicates.length > 0) {
      return json({
        error: "Username already exists. Choose another."
      }, 409);
    }

    // 7. CREATE AUTH USER

    const createResponse = await fetch(
      `${URL}/auth/v1/admin/users`,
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
      return json({
        error: `AUTH ACCOUNT CREATION FAILED: HTTP ${createResponse.status} — ${JSON.stringify(createdUser)}`,
        details: createdUser
      }, createResponse.status);
    }

    if (!createdUser?.id) {
      return json({
        error: "Supabase did not return a valid user ID.",
        details: createdUser
      }, 500);
    }

    // 8. PREPARE PROFILE DATA

    const profileData = {
      id: createdUser.id,
      username,
      display_name: displayName,
      role: "student",
      grade
    };

    const profileLookup = await fetch(
      `${URL}/rest/v1/profiles?id=eq.${encodeURIComponent(createdUser.id)}&select=id`,
      {
        headers: adminHeaders
      }
    );

    if (!profileLookup.ok) {
      const diagnostic = await readResponse(profileLookup);
      const rollback = await rollbackUser(createdUser.id, adminHeaders, URL);

      return json({
        error: `PROFILE LOOKUP FAILED: HTTP ${profileLookup.status} — ${JSON.stringify(diagnostic)}`,
        rollback
      }, 500);
    }

    const existingProfiles = await readResponse(profileLookup);

    // 9. UPDATE EXISTING PROFILE OR INSERT NEW PROFILE

    let profileResponse;

    if (Array.isArray(existingProfiles) && existingProfiles.length > 0) {
      // Supabase trigger already created the profile.
      // Update it instead of inserting a duplicate.

      profileResponse = await fetch(
        `${URL}/rest/v1/profiles?id=eq.${encodeURIComponent(createdUser.id)}`,
        {
          method: "PATCH",
          headers: {
            ...adminHeaders,
            "Content-Type": "application/json",
            Prefer: "return=minimal"
          },
          body: JSON.stringify({
            username,
            display_name: displayName,
            role: "student",
            grade
          })
        }
      );
    } else {
      // No automatic profile was created, so insert one.

      profileResponse = await fetch(
        `${URL}/rest/v1/profiles`,
        {
          method: "POST",
          headers: {
            ...adminHeaders,
            "Content-Type": "application/json",
            Prefer: "return=minimal"
          },
          body: JSON.stringify(profileData)
        }
      );
    }

    if (!profileResponse.ok) {
      const diagnostic = await readResponse(profileResponse);
      const rollback = await rollbackUser(createdUser.id, adminHeaders, URL);

      const databaseMessage = [
        diagnostic.code,
        diagnostic.message,
        diagnostic.details,
        diagnostic.hint
      ].filter(Boolean).join(" | ");

      return json({
        error: `STUDENT PROFILE SAVE FAILED: HTTP ${profileResponse.status} — ${databaseMessage || JSON.stringify(diagnostic)}`,
        details: diagnostic,
        rollback
      }, 500);
    }

    // 10. SUCCESS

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
      error: `UNEXPECTED SERVER ERROR: ${error?.message || String(error)}`
    }, 500);
  }
}
