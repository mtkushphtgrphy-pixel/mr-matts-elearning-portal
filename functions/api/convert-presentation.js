function json(data, status = 200) {
  return new Response(JSON.stringify(data), {
    status,
    headers: { "Content-Type": "application/json", "Cache-Control": "no-store" }
  });
}

async function verifyTeacher(request, env) {
  const token = (request.headers.get("Authorization") || "").replace(/^Bearer\\s+/i, "");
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
    const detail = data?.message || data?.error?.message || data?.error || data?.msg ||
      (text && !data ? text.slice(0, 300) : "");
    throw new Error(detail ? fallback + " " + detail : fallback);
  }
  return data;
}

function makeSignedStorageUrl(signedURL, baseUrl) {
  const value = String(signedURL || "").trim();
  if (!value) throw new Error("Supabase did not return a temporary file link.");
  if (/^https:\/\//i.test(value)) return value;
  if (value.startsWith("/storage/v1/")) return baseUrl + value;
  return baseUrl + "/storage/v1/" + value.replace(/^\/+/, "");
}

async function convertOne(filePath, user, env, baseUrl) {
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
  const sourceResponse = await fetch(baseUrl + sourceQuery, { headers: serviceHeaders(env) });
  const sourceRows = await readJson(sourceResponse, "Could not verify the uploaded presentation.");
  const source = sourceRows?.[0];
  if (!source) throw new Error("The uploaded presentation could not be found in the resource library.");

  const pdfPath = filePath.replace(/\.(pptx|ppt)$/i, ".pdf");
  const existingQuery = "/rest/v1/resources?file_path=eq." + encodeURIComponent(pdfPath) +
    "&created_by=eq." + encodeURIComponent(user.id) + "&select=id";
  const existingResponse = await fetch(baseUrl + existingQuery, { headers: serviceHeaders(env) });
  const existingRows = await readJson(existingResponse, "Could not check for an existing PDF.");
  if (existingRows?.length) return { success: true, alreadyExists: true, filePath, pdfPath };

  const signPath = filePath.split("/").map(encodeURIComponent).join("/");
  const signResponse = await fetch(
    baseUrl + "/storage/v1/object/sign/" + bucket + "/" + signPath,
    {
      method: "POST",
      headers: serviceHeaders(env, { "Content-Type": "application/json" }),
      body: JSON.stringify({ expiresIn: 3600 })
    }
  );
  const signed = await readJson(signResponse, "Supabase could not create a temporary presentation link.");
  const signedUrl = makeSignedStorageUrl(signed?.signedURL, baseUrl);

  // CloudConvert's synchronous job endpoint waits for conversion and redirects
  // to the exported PDF. Manual redirect handling makes the download explicit
  // and avoids treating a redirect response as if it were the PDF itself.
  const inputName = source.file_name || filePath.split("/").pop() || "presentation.pptx";
  const formBody = {
    tasks: {
      "import-presentation": {
        operation: "import/url",
        url: signedUrl,
        filename: inputName
      },
      "convert-to-pdf": {
        operation: "convert",
        input: "import-presentation",
        input_format: /\.ppt$/i.test(filePath) ? "ppt" : "pptx",
        output_format: "pdf"
      },
      "export-pdf": {
        operation: "export/url",
        input: "convert-to-pdf"
      }
    },
    redirect: true
  };

  let conversionResponse;
  try {
    conversionResponse = await fetch("https://sync.api.cloudconvert.com/v2/jobs", {
      method: "POST",
      headers: {
        Authorization: "Bearer " + env.CLOUDCONVERT_API_KEY,
        "Content-Type": "application/json"
      },
      body: JSON.stringify(formBody),
      redirect: "manual",
      signal: AbortSignal.timeout(180000)
    });
  } catch (error) {
    if (error.name === "TimeoutError" || error.name === "AbortError") {
      throw new Error("CloudConvert took too long to process this presentation. The PowerPoint is uploaded safely; try converting it again from the Resource Library.");
    }
    throw new Error("Could not reach CloudConvert. Check the CloudConvert service and try again.");
  }

  let pdfResponse = conversionResponse;
  if (conversionResponse.status >= 300 && conversionResponse.status < 400) {
    const exportUrl = conversionResponse.headers.get("Location");
    if (!exportUrl) throw new Error("CloudConvert completed the job but did not provide a PDF download link.");
    try {
      pdfResponse = await fetch(exportUrl, {
        signal: AbortSignal.timeout(90000)
      });
    } catch {
      throw new Error("CloudConvert created the PDF, but the download timed out. Try again from the Resource Library.");
    }
  }

  if (!pdfResponse.ok) {
    const detail = await pdfResponse.text().catch(() => "");
    let message = detail.slice(0, 350);
    try {
      const parsed = JSON.parse(detail);
      message = parsed.message || parsed.errors?.[0]?.message || parsed.error?.message || message;
    } catch {}
    if (conversionResponse.status === 401 || conversionResponse.status === 403) {
      throw new Error("CloudConvert rejected the API key. Check that the key is active and has the task.write permission.");
    }
    if (conversionResponse.status === 422) {
      throw new Error("CloudConvert could not read this PowerPoint. Check that the file opens correctly in PowerPoint and try again. " + message);
    }
    throw new Error("CloudConvert conversion failed (" + pdfResponse.status + "). " + message);
  }

  const pdfBytes = await pdfResponse.arrayBuffer();
  const signature = new Uint8Array(pdfBytes.slice(0, 5));
  if (signature.length < 5 || String.fromCharCode(...signature) !== "%PDF-") {
    const contentType = pdfResponse.headers.get("Content-Type") || "unknown";
    throw new Error("CloudConvert did not return a PDF (received " + contentType + "). Check the API key permissions and CloudConvert job result.");
  }

  const pdfFileName = inputName.replace(/\.(pptx|ppt)$/i, ".pdf");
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
      title: (source.title || inputName || "Presentation") + " — PDF Notes",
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
    if (!env.CLOUDCONVERT_API_KEY) {
      throw new Error("CloudConvert is not configured. Add CLOUDCONVERT_API_KEY to Cloudflare Pages secrets.");
    }

    const user = await verifyTeacher(request, env);
    const body = await request.json();
    const requestedPaths = Array.isArray(body.filePaths) ? body.filePaths : [body.filePath];
    const filePaths = [...new Set(requestedPaths.map(path => String(path || "").trim()).filter(Boolean))];

    if (!filePaths.length || filePaths.length > 10) {
      return json({ success: false, error: "Submit between 1 and 10 PowerPoint files per request." }, 400);
    }

    const baseUrl = env.SUPABASE_URL.replace(/\/$/, "");
    const results = [];
    for (const filePath of filePaths) {
      try {
        results.push(await convertOne(filePath, user, env, baseUrl));
      } catch (error) {
        console.error("CloudConvert conversion failed for", filePath, error);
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
    console.error("CloudConvert presentation conversion error:", error);
    return json({
      success: false,
      error: error.message || "Presentation conversion failed."
    }, 500);
  }
}
