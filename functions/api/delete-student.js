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

  try {
    let URL = env.SUPABASE_URL || "";
    while (URL.endsWith("/")) URL = URL.slice(0, -1);
    const ANON = env.SUPABASE_ANON_KEY;
    const SERVICE = env.SUPABASE_SERVICE_ROLE_KEY;

    if (!URL || !ANON || !SERVICE) {
      return json({ error: "Missing Supabase environment variables." }, 500);
    }

    const authorization = request.headers.get("Authorization");
    if (!authorization?.startsWith("Bearer ")) {
      return json({ error: "Please sign in again." }, 401);
    }

    const token = authorization.slice(7);
    const authResponse = await fetch(`${URL}/auth/v1/user`, {
      headers: { apikey: ANON, Authorization: `Bearer ${token}` }
    });

    if (!authResponse.ok) {
      return json({ error: "Teacher authentication failed.", details: await readResponse(authResponse) }, 401);
    }

    const teacher = await readResponse(authResponse);
    if (!teacher?.id) return json({ error: "Could not identify teacher." }, 401);

    const teacherProfileResponse = await fetch(
      `${URL}/rest/v1/profiles?id=eq.${encodeURIComponent(teacher.id)}&select=role`,
      { headers: { apikey: ANON, Authorization: `Bearer ${token}` } }
    );

    if (!teacherProfileResponse.ok) {
      return json({ error: "Could not verify teacher permissions." }, 403);
    }

    const teacherProfiles = await readResponse(teacherProfileResponse);
    if (!Array.isArray(teacherProfiles) || teacherProfiles[0]?.role !== "teacher") {
      return json({ error: "Only teachers can delete student accounts." }, 403);
    }

    let body;
    try {
      body = await request.json();
    } catch {
      return json({ error: "Invalid request data." }, 400);
    }

    const studentId = String(body.student_id || "").trim();
    if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(studentId)) {
      return json({ error: "A valid student account ID is required." }, 400);
    }

    if (studentId === teacher.id) {
      return json({ error: "You cannot delete your own account." }, 400);
    }

    const adminHeaders = {
      apikey: SERVICE,
      Authorization: `Bearer ${SERVICE}`
    };

    const targetResponse = await fetch(
      `${URL}/rest/v1/profiles?id=eq.${encodeURIComponent(studentId)}&select=id,role,display_name,username`,
      { headers: adminHeaders }
    );

    if (!targetResponse.ok) {
      return json({ error: "Could not verify the selected student account.", details: await readResponse(targetResponse) }, 500);
    }

    const targets = await readResponse(targetResponse);
    if (!Array.isArray(targets) || targets.length !== 1 || targets[0].role !== "student") {
      return json({ error: "The selected account is not an existing student account." }, 404);
    }

    // Delete the Supabase Auth user first. The linked profile is then removed
    // by the project's auth/profile relationship (and explicitly cleaned up below).
    const deleteAuthResponse = await fetch(
      `${URL}/auth/v1/admin/users/${encodeURIComponent(studentId)}`,
      { method: "DELETE", headers: adminHeaders }
    );

    if (!deleteAuthResponse.ok) {
      return json({
        error: "Supabase could not delete this student's login account.",
        details: await readResponse(deleteAuthResponse)
      }, deleteAuthResponse.status);
    }

    const cleanupResponse = await fetch(
      `${URL}/rest/v1/profiles?id=eq.${encodeURIComponent(studentId)}&role=eq.student`,
      { method: "DELETE", headers: { ...adminHeaders, Prefer: "return=minimal" } }
    );

    if (!cleanupResponse.ok) {
      return json({
        success: true,
        warning: "The login was deleted, but the profile cleanup needs attention.",
        details: await readResponse(cleanupResponse)
      }, 200);
    }

    return json({
      success: true,
      message: "Student account deleted successfully.",
      student: {
        id: studentId,
        display_name: targets[0].display_name,
        username: targets[0].username
      }
    });
  } catch (error) {
    return json({ error: `Unexpected server error: ${error?.message || String(error)}` }, 500);
  }
}
