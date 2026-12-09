import { supabase } from "./supabase.js";

const BUCKET = "private-student-files";
const $ = id => document.getElementById(id);
const esc = value => String(value ?? "").replace(/[&<>"']/g, c => ({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));
let activeStudent = null;

async function initPrivateFiles() {
  const dashboard = document.querySelector("#page-dashboard .home-shell");
  if (!dashboard || document.getElementById("privateStudentFiles")) return;
  const section = document.createElement("section");
  section.id = "privateStudentFiles";
  section.className = "home-feature-card";
  section.style.cssText = "grid-column:1/-1;margin-top:18px;padding:22px";
  section.innerHTML = `
    <div style="display:flex;justify-content:space-between;align-items:center;gap:12px;flex-wrap:wrap">
      <div><p class="home-eyebrow" style="margin:0 0 5px">DIRECT FROM YOUR TEACHER</p><h2 style="margin:0">My Private Files</h2><p style="margin:6px 0 0;color:var(--muted)">Files and make-up assessments assigned specifically to you.</p></div>
      <span id="privateStudentFileCount" class="tag">Loading…</span>
    </div>
    <div id="privateStudentFileList" style="margin-top:14px"><div class="empty-state">Loading your files…</div></div>`;
  dashboard.appendChild(section);

  const { data: sessionData, error: sessionError } = await supabase.auth.getSession();
  if (sessionError) throw sessionError;
  activeStudent = sessionData.session?.user;
  if (!activeStudent) return;
  const { data, error } = await supabase.from("private_file_recipients")
    .select("id,viewed_at,distribution:private_file_distributions(id,title,description,file_path,file_name,mime_type,category,due_at,expires_at,created_at,published)")
    .eq("student_id", activeStudent.id);
  if (error) throw error;
  const rows = (data || []).filter(row => row.distribution?.published)
    .sort((a,b) => new Date(b.distribution.created_at) - new Date(a.distribution.created_at));
  $("privateStudentFileCount").textContent = rows.length + " assigned";
  const host = $("privateStudentFileList");
  if (!rows.length) {
    host.innerHTML = '<div class="empty-state" style="margin-top:14px">You do not have any privately assigned files right now.</div>';
    return;
  }
  host.innerHTML = rows.map(row => {
    const item = row.distribution;
    const expired = item.expires_at && Date.parse(item.expires_at) <= Date.now();
    return `<article style="display:flex;align-items:center;justify-content:space-between;gap:14px;flex-wrap:wrap;padding:14px 0;border-bottom:1px solid var(--line)">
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
    try {
      const { data: signed, error: signedError } = await supabase.storage.from(BUCKET).createSignedUrl(row.distribution.file_path, 300, { download: false });
      if (signedError) throw signedError;
      await supabase.from("private_file_recipients").update({ viewed_at: new Date().toISOString() }).eq("id", row.id).eq("student_id", activeStudent.id);
      row.viewed_at = row.viewed_at || new Date().toISOString();
      const link = document.createElement("a");
      link.href = signed.signedUrl;
      link.target = "_blank";
      link.rel = "noopener noreferrer";
      document.body.appendChild(link);
      link.click();
      link.remove();
      button.textContent = "Viewed · Open again";
    } catch (error) {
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
