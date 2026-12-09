import { supabase } from "./supabase.js";

const BUCKET = "private-student-files";
const $ = id => document.getElementById(id);
const esc = value => String(value ?? "").replace(/[&<>"']/g, c => ({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));
let activeStudent = null;

async function initPrivateFiles() {
  const library = document.getElementById("page-library");
  if (!library || document.getElementById("privateStudentFiles")) return;
  const section = document.createElement("section");
  section.id = "privateStudentFiles";
  section.className = "panel private-library-panel";
  section.style.cssText = "margin:22px 0;padding:22px;border:1px solid var(--line);border-radius:18px;background:var(--surface);box-shadow:var(--shadow)";
  section.innerHTML = `
    <div style="display:flex;justify-content:space-between;align-items:center;gap:12px;flex-wrap:wrap">
      <div><p class="eyebrow" style="margin:0 0 5px">SHARED PRIVATELY WITH YOU</p><h2 style="margin:0;color:var(--text)">My Private Files</h2><p style="margin:6px 0 0;color:var(--muted)">Files and make-up assessments assigned specifically to your account.</p></div>
      <span id="privateStudentFileCount" class="tag">Loading…</span>
    </div>
    <div id="privateStudentFileList" style="margin-top:14px"><div class="empty-state">Loading your files…</div></div>`;
  const overview = library.querySelector("#library-overview");
  if (overview) overview.insertAdjacentElement("afterend", section);
  else library.insertBefore(section, library.firstChild);

  const { data: sessionData, error: sessionError } = await supabase.auth.getSession();
  if (sessionError) throw sessionError;
  activeStudent = sessionData.session?.user;
  if (!activeStudent) return;
  const { data, error } = await supabase.from("private_file_recipients")
    .select("id,viewed_at,created_at,distribution:private_file_distributions(id,title,description,file_path,file_name,mime_type,category,due_at,expires_at,created_at,published)")
    .eq("student_id", activeStudent.id);
  if (error) throw error;
  const rows = (data || []).filter(row => row.distribution?.published)
    .sort((a,b) => new Date(b.created_at || b.distribution.created_at) - new Date(a.created_at || a.distribution.created_at));
  $("privateStudentFileCount").textContent = rows.length + " assigned";
  const host = $("privateStudentFileList");
  if (!rows.length) {
    host.innerHTML = '<div class="empty-state" style="margin-top:14px">You do not have any privately assigned files right now.</div>';
    return;
  }
  host.innerHTML = rows.map(row => {
    const item = row.distribution;
    const expired = item.expires_at && Date.parse(item.expires_at) <= Date.now();
    return `<article id="private-file-${esc(row.id)}" style="display:flex;align-items:center;justify-content:space-between;gap:14px;flex-wrap:wrap;padding:14px 0;border-bottom:1px solid var(--line)">
      <div style="min-width:0;flex:1"><div style="display:flex;gap:8px;align-items:center;flex-wrap:wrap"><strong>${esc(item.title)}</strong><span class="tag">${item.category === "assessment" ? "Make-up assessment" : "Private file"}</span>${row.viewed_at ? '<span class="tag">Viewed</span>' : '<span class="tag">New</span>'}</div>
      <p style="margin:5px 0;color:var(--muted);font-size:13px">${esc(item.description || item.file_name)}${item.due_at ? " · Due " + new Date(item.due_at).toLocaleString() : ""}</p>${expired ? '<small style="color:var(--muted)">Access expired</small>' : ""}</div>
      <button type="button" class="btn btn-primary" data-private-open="${esc(row.id)}" ${expired ? "disabled" : ""}>${/\.(html?|xhtml)$/i.test(item.file_name) ? "Open test" : "Open file"}</button>
    </article>`;
  }).join("");
  host.addEventListener("click", async event => {
    const button = event.target.closest("[data-private-open]");
    if (!button) return;
    const row = rows.find(entry => entry.id === button.dataset.privateOpen);
    if (!row) return;
    button.disabled = true;
    // Open a tab immediately inside the user's click gesture. Some browsers
    // block tabs created only after an awaited network request.
    const previewWindow = window.open("about:blank", "_blank");
    try {
      const item = row.distribution;
      const isHtml = /\\.(html?|xhtml)$/i.test(item.file_name || "");
      const { data: signed, error: signedError } = await supabase.storage.from(BUCKET).createSignedUrl(item.file_path, 300);
      if (signedError) throw signedError;

      let destination = signed.signedUrl;
      if (isHtml) {
        // Some existing Storage objects are served as text/plain even though
        // their contents are HTML. Re-wrap the bytes with an explicit HTML
        // MIME type so the browser parses and runs the assessment instead of
        // displaying its source code.
        const response = await fetch(signed.signedUrl);
        if (!response.ok) throw new Error("The HTML assessment could not be downloaded (" + response.status + ").");
        const source = await response.arrayBuffer();
        const htmlBlob = new Blob([source], { type: "text/html;charset=utf-8" });
        destination = URL.createObjectURL(htmlBlob);
        // Keep the object URL alive long enough for the new tab to load it.
        window.setTimeout(() => URL.revokeObjectURL(destination), 5 * 60 * 1000);
      }

      if (previewWindow && !previewWindow.closed) {
        previewWindow.opener = null;
        previewWindow.location.replace(destination);
      } else {
        const link = document.createElement("a");
        link.href = destination;
        link.target = "_blank";
        link.rel = "noopener noreferrer";
        document.body.appendChild(link);
        link.click();
        link.remove();
      }

      await supabase.from("private_file_recipients").update({ viewed_at: new Date().toISOString() }).eq("id", row.id).eq("student_id", activeStudent.id);
      row.viewed_at = row.viewed_at || new Date().toISOString();
      const rowCard = document.getElementById("private-file-" + row.id);
      rowCard?.querySelectorAll(".tag")?.[1]?.replaceChildren(document.createTextNode("Viewed"));
      button.textContent = "Viewed · Open again";
    } catch (error) {
      if (previewWindow && !previewWindow.closed) previewWindow.close();
      console.error(error);
      alert(error.message || "Unable to open this file.");
    } finally { button.disabled = false; }
  });
}

initPrivateFiles().catch(error => {
  console.error("Private student files failed to load", error);
  const host = document.getElementById("privateStudentFileList");
  if (host) host.textContent = "Unable to load assigned files. Please refresh or contact your teacher.";
});
