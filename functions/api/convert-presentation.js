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
    const filePath = String(body.filePath || "").trim();

    if (!filePath || filePath.length > 500 || filePath.includes("..") || !filePath.startsWith(user.id + "/")) {
      return json({ success: false, error: "Invalid presentation file." }, 400);
    }
    if (!/\.(pptx|ppt)$/i.test(filePath)) {
      return json({ success: false, error: "Only PowerPoint presentations can be converted." }, 400);
    }

    const baseUrl = env.SUPABASE_URL.replace(/\/$/, "");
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
    if (existingRows?.length) {
      return json({ success: true, alreadyExists: true, pdfPath });
    }

    // Create a short-lived signed URL so CloudConvert can fetch the private
    // original from Supabase Storage without exposing any service credentials.
    const signPath = filePath.split("/").map(encodeURIComponent).join("/");
    const signResponse = await fetch(
      baseUrl + "/storage/v1/object/sign/" + bucket + "/" + signPath,
      {
        method: "POST",
        headers: serviceHeaders(env, { "Content-Type": "application/json" }),
        body: JSON.stringify({ expiresIn: 3600 })
      }
    );
    const signed = await readJson(signResponse, "Could not create a temporary presentation link.");
    const signedUrl = /^https?:\/\//i.test(signed?.signedURL || "")
      ? signed.signedURL
      : baseUrl + "/storage/v1" + String(signed?.signedURL || "");
    if (!signed?.signedURL) throw new Error("Supabase did not return a temporary file link.");

    // CloudConvert's synchronous job endpoint returns the exported PDF after
    // the import -> convert -> export job has completed.
    const conversionResponse = await fetch("https://sync.api.cloudconvert.com/v2/jobs", {
      method: "POST",
      headers: {
        Authorization: "Bearer " + env.CLOUDCONVERT_API_KEY,
        "Content-Type": "application/json"
      },
      body: JSON.stringify({
        tasks: {
          "import-presentation": {
            operation: "import/url",
            url: signedUrl,
            filename: source.file_name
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
      })
    });
    if (!conversionResponse.ok) {
      const detail = await conversionResponse.text();
      throw new Error("CloudConvert could not convert this presentation. " + detail.slice(0, 350));
    }

    const pdfBytes = await conversionResponse.arrayBuffer();
    const signature = new Uint8Array(pdfBytes.slice(0, 5));
    if (signature.length < 5 || String.fromCharCode(...signature) !== "%PDF-") {
      throw new Error("CloudConvert did not return a valid PDF file.");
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

    return json({ success: true, pdfPath, fileName: pdfFileName });
  } catch (error) {
    console.error("Presentation conversion error:", error);
    return json({
      success: false,
      error: error.message || "Presentation conversion failed."
    }, 500);
  }
}
