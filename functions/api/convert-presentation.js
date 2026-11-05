function json(data, status = 200) {
  return new Response(JSON.stringify(data), {
    status,
    headers: { "Content-Type": "application/json", "Cache-Control": "no-store" }
  });
}

async function verifyTeacher(request, env) {
  const token = (request.headers.get("Authorization") || "").replace(/^Bearer\s+/i, "");
  if (!token) throw new Error("Please sign in again.");

  const headers = {
    apikey: env.SUPABASE_ANON_KEY,
    Authorization: "Bearer " + token
  };
  const userResponse = await fetch(env.SUPABASE_URL + "/auth/v1/user", { headers });
  if (!userResponse.ok) throw new Error("Your session is invalid or expired.");
  const user = await userResponse.json();

  const profileResponse = await fetch(
    env.SUPABASE_URL + "/rest/v1/profiles?id=eq." + encodeURIComponent(user.id) + "&select=role",
    { headers }
  );
  if (!profileResponse.ok) throw new Error("Unable to verify teacher permissions.");
  const profiles = await profileResponse.json();
  if (!profiles?.length || profiles[0].role !== "teacher") {
    throw new Error("Only teachers can convert lesson presentations.");
  }
  return user;
}

function serviceHeaders(env, extra = {}) {
  return {
    apikey: env.SUPABASE_SERVICE_ROLE_KEY,
    Authorization: "Bearer " + env.SUPABASE_SERVICE_ROLE_KEY,
    ...extra
  };
}

async function readJson(response, fallback) {
  const text = await response.text();
  let data = null;
  try { data = text ? JSON.parse(text) : null; } catch { data = null; }
  if (!response.ok) {
    throw new Error(data?.message || data?.error || data?.msg || fallback);
  }
  return data;
}

async function convertOne(filePath, user, env, baseUrl, gotenbergUrl) {
  if (!filePath || filePath.length > 500 || filePath.includes("..") || !filePath.startsWith(user.id + "/")) {
    throw new Error("Invalid presentation file path.");
  }
  if (!/\.(pptx|ppt)$/i.test(filePath)) {
    throw new Error("Only PowerPoint presentations can be converted.");
  }

  const bucket = "learning-materials";
  const sourceQuery = "/rest/v1/resources?file_path=eq." + encodeURIComponent(filePath) +
    "&created_by=eq." + encodeURIComponent(user.id) +
    "&select=title,description,grade,subject,file_name,file_path,mime_type,published,created_by";
  const sourceResponse = await fetch(baseUrl + sourceQuery, {
    headers: serviceHeaders(env)
  });
  const sourceRows = await readJson(sourceResponse, "Could not verify the uploaded presentation.");
  const source = sourceRows?.[0];
  if (!source) throw new Error("The uploaded presentation could not be found.");

  const pdfPath = filePath.replace(/\.(pptx|ppt)$/i, ".pdf");
  const existingQuery = "/rest/v1/resources?file_path=eq." + encodeURIComponent(pdfPath) +
    "&created_by=eq." + encodeURIComponent(user.id) + "&select=id";
  const existingResponse = await fetch(baseUrl + existingQuery, {
    headers: serviceHeaders(env)
  });
  const existingRows = await readJson(existingResponse, "Could not check for an existing PDF.");
  if (existingRows?.length) return { success: true, alreadyExists: true, filePath, pdfPath };

  // Download the original privately from Supabase; do not expose signed URLs
  // or service credentials to the external conversion service.
  const downloadResponse = await fetch(
    baseUrl + "/storage/v1/object/" + bucket + "/" + filePath.split("/").map(encodeURIComponent).join("/"),
    { headers: serviceHeaders(env) }
  );
  if (!downloadResponse.ok) {
    throw new Error("Could not download the original presentation from Supabase Storage.");
  }
  const sourceBytes = await downloadResponse.arrayBuffer();
  if (!sourceBytes.byteLength) throw new Error("The uploaded PowerPoint file is empty.");
  if (sourceBytes.byteLength > 50 * 1024 * 1024) {
    throw new Error("This presentation exceeds the 50 MB conversion limit.");
  }

  const form = new FormData();
  const fileBlob = new Blob([sourceBytes], {
    type: /\.ppt$/i.test(filePath)
      ? "application/vnd.ms-powerpoint"
      : "application/vnd.openxmlformats-officedocument.presentationml.presentation"
  });
  form.append("files", fileBlob, source.file_name || filePath.split("/").pop());

  const conversionResponse = await fetch(gotenbergUrl.replace(/\/+$/, "") + "/forms/libreoffice/convert", {
    method: "POST",
    body: form,
    signal: AbortSignal.timeout(180000)
  });
  if (!conversionResponse.ok) {
    const detail = await conversionResponse.text();
    throw new Error("Gotenberg conversion failed (" + conversionResponse.status + "): " + detail.slice(0, 300));
  }

  const pdfBytes = await conversionResponse.arrayBuffer();
  const signature = new Uint8Array(pdfBytes.slice(0, 5));
  if (signature.length < 5 || String.fromCharCode(...signature) !== "%PDF-") {
    throw new Error("Gotenberg did not return a valid PDF file.");
  }

  const pdfFileName = (source.file_name || "presentation").replace(/\.(pptx|ppt)$/i, ".pdf");
  const uploadResponse = await fetch(
    baseUrl + "/storage/v1/object/" + bucket + "/" + pdfPath.split("/").map(encodeURIComponent).join("/"),
    {
      method: "POST",
      headers: serviceHeaders(env, {
        "Content-Type": "application/pdf",
        "x-upsert": "true"
      }),
      body: pdfBytes
    }
  );
  await readJson(uploadResponse, "Could not save the converted PDF to Supabase Storage.");

  const resourceResponse = await fetch(baseUrl + "/rest/v1/resources", {
    method: "POST",
    headers: serviceHeaders(env, {
      "Content-Type": "application/json",
      Prefer: "return=representation"
    }),
    body: JSON.stringify({
      title: (source.title || source.file_name || "Presentation") + " — PDF Notes",
      description: source.description || "Automatically converted PDF lesson notes.",
      grade: source.grade,
      subject: source.subject,
      resource_type: "notes",
      file_name: pdfFileName,
      file_path: pdfPath,
      mime_type: "application/pdf",
      published: source.published === true,
      created_by: user.id
    })
  });
  await readJson(resourceResponse, "The PDF was uploaded, but its resource record could not be saved.");

  return { success: true, alreadyExists: false, filePath, pdfPath, fileName: pdfFileName };
}

export async function onRequestPost({ request, env }) {
  try {
    if (!env.SUPABASE_URL || !env.SUPABASE_ANON_KEY || !env.SUPABASE_SERVICE_ROLE_KEY) {
      throw new Error("Supabase server configuration is incomplete. Check the existing Supabase secrets in Cloudflare.");
    }
    if (!env.GOTENBERG_URL) {
      throw new Error("Gotenberg is not configured yet. Add the Google Cloud Run service URL as GOTENBERG_URL in Cloudflare Pages variables.");
    }

    const user = await verifyTeacher(request, env);
    const body = await request.json();
    const requestedPaths = Array.isArray(body.filePaths)
      ? body.filePaths
      : [body.filePath];
    const filePaths = [...new Set(requestedPaths.map(path => String(path || "").trim()).filter(Boolean))];

    if (!filePaths.length || filePaths.length > 10) {
      return json({ success: false, error: "Submit between 1 and 10 PowerPoint files per request." }, 400);
    }

    const baseUrl = env.SUPABASE_URL.replace(/\/$/, "");
    const gotenbergUrl = String(env.GOTENBERG_URL).trim();
    if (!/^https:\/\/[a-z0-9.-]+(?::\d+)?(?:\/.*)?$/i.test(gotenbergUrl)) {
      return json({ success: false, error: "GOTENBERG_URL must be a valid HTTPS Cloud Run URL." }, 500);
    }

    const results = [];
    for (const filePath of filePaths) {
      try {
        results.push(await convertOne(filePath, user, env, baseUrl, gotenbergUrl));
      } catch (error) {
        console.error("Gotenberg conversion failed for", filePath, error);
        results.push({
          success: false,
          filePath,
          error: error.message || "Presentation conversion failed."
        });
      }
    }

    const success = results.every(result => result.success || result.alreadyExists);
    return json({ success, results }, success ? 200 : 207);
  } catch (error) {
    console.error("Gotenberg presentation conversion error:", error);
    return json({
      success: false,
      error: error.message || "Presentation conversion failed."
    }, 500);
  }
}
