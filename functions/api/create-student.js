
export async function onRequestPost({ request, env }) {
  const json = (data, status = 200) =>
    new Response(JSON.stringify(data), {
      status,
      headers: {
        "Content-Type": "application/json"
      }
    });

  try {
    const {
      SUPABASE_URL,
      SUPABASE_ANON_KEY,
      SUPABASE_SERVICE_ROLE_KEY
    } = env;

    // ------------------------------------------
    // 1. CHECK SERVER CONFIGURATION
    // ------------------------------------------

    if (
      !SUPABASE_URL ||
      !SUPABASE_ANON_KEY ||
      !SUPABASE_SERVICE_ROLE_KEY
    ) {
      return json({
        error: "Server configuration is incomplete. Check your Cloudflare environment variables."
      }, 500);
    }

    // ------------------------------------------
    // 2. VERIFY AUTHENTICATION
    // ------------------------------------------

    const authorization = request.headers.get("Authorization");

    if (!authorization || !authorization.startsWith("Bearer ")) {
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
      return json({
        error: "Your login session is invalid or expired. Please sign in again."
      }, 401);
    }

    const authenticatedUser = await authResponse.json();

    if (!authenticatedUser?.id) {
      return json({
        error: "Could not identify your authenticated account."
      }, 401);
    }

    // ------------------------------------------
    // 3. VERIFY TEACHER ROLE
    // ------------------------------------------
    // IMPORTANT:
    // Use the user's own access token here.
    // The profiles_select_own RLS policy permits
    // users to read their own profile.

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
      const diagnostic = await profileResponse.text();

      return json({
        error: "Could not verify teacher permissions.",
        details: `Supabase profile lookup returned HTTP ${profileResponse.status}.`,
        diagnostic
      }, 500);
    }

    const profiles = await profileResponse.json();

    if (!Array.isArray(profiles) || profiles.length === 0) {
      return json({
        error: "Your account has no portal profile. Check the profiles table in Supabase."
      }, 403);
    }

    if (profiles[0].role !== "teacher") {
      return json({
        error: "Only teachers can create student accounts."
      }, 403);
    }

    // ------------------------------------------
    // 4. READ STUDENT DETAILS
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
    // 7. CHECK DUPLICATE USERNAME
    // ------------------------------------------

    const duplicateResponse = await fetch(
      `${SUPABASE_URL}/rest/v1/profiles?username=eq.${encodeURIComponent(username)}&select=id`,
      {
        headers: {
          apikey: SUPABASE_SERVICE_ROLE_KEY,
          Authorization: `Bearer ${SUPABASE_SERVICE_ROLE_KEY}`
        }
      }
    );

    if (!duplicateResponse.ok) {
      const diagnostic = await duplicateResponse.text();

      return json({
        error: "Could not check username availability.",
        details: `Supabase returned HTTP ${duplicateResponse.status}.`,
        diagnostic
      }, 500);
    }

    const duplicates = await duplicateResponse.json();

    if (duplicates.length > 0) {
      return json({
        error: "That username is already taken. Please choose another."
      }, 409);
    }

    // ------------------------------------------
    // 8. CREATE AUTHENTICATION ACCOUNT
    // ------------------------------------------

    const createResponse = await fetch(
      `${SUPABASE_URL}/auth/v1/admin/users`,
      {
        method: "POST",
        headers: {
          "Content-Type": "application/json",
          apikey: SUPABASE_SERVICE_ROLE_KEY,
          Authorization: `Bearer ${SUPABASE_SERVICE_ROLE_KEY}`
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

    const createdUser = await createResponse.json();

    if (!createResponse.ok) {
      return json({
        error:
          createdUser.msg ||
          createdUser.message ||
          createdUser.error_description ||
          "Could not create the student account.",
        details: `Supabase Auth returned HTTP ${createResponse.status}.`
      }, createResponse.status);
    }

    if (!createdUser?.id) {
      return json({
        error: "Supabase created an unexpected authentication response."
      }, 500);
    }

    // ------------------------------------------
    // 9. CREATE STUDENT PROFILE
    // ------------------------------------------

    const profileInsert = await fetch(
      `${SUPABASE_URL}/rest/v1/profiles?on_conflict=id`,
      {
        method: "POST",
        headers: {
          "Content-Type": "application/json",
          apikey: SUPABASE_SERVICE_ROLE_KEY,
          Authorization: `Bearer ${SUPABASE_SERVICE_ROLE_KEY}`,
          Prefer: "resolution=merge-duplicates,return=minimal"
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
      const errorText = await profileInsert.text();

      // Roll back the Auth account if the
      // profile could not be created.

      await fetch(
        `${SUPABASE_URL}/auth/v1/admin/users/${createdUser.id}`,
        {
          method: "DELETE",
          headers: {
            apikey: SUPABASE_SERVICE_ROLE_KEY,
            Authorization: `Bearer ${SUPABASE_SERVICE_ROLE_KEY}`
          }
        }
      );

      return json({
        error: "The student profile could not be created. The authentication account was rolled back.",
        details: errorText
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
      error: error.message || "An unexpected server error occurred."
    }, 500);
  }
}
