import { supabase } from "./supabase.js";

const BUCKET = "private-student-files";
const MAX_FILE_SIZE = 50 * 1024 * 1024;
const $ = id => document.getElementById(id);
const esc = value => String(value ?? "").replace(/[&<>"']/g, c => ({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));
let currentTeacher = null;
let students = [];
let distributions = [];

function toast(message, type = "success") {
  const host = document.getElementById("toastContainer");
  if (host) {
    const el = document.createElement("div");
    el.className = "toast " + type;
    el.textContent = message;
    host.appendChild(el);
    setTimeout(() => el.remove(), 4000);
  } else alert(message);
}

function ensureUI() {
  const navHost = document.querySelector(".sidebar");
  const main = document.querySelector(".main");
  if (!navHost || !main || $("privateDistributionNav")) return;
  const nav = document.createElement("button");
  nav.className = "nav-item";
  nav.id = "privateDistributionNav";
  nav.dataset.page = "distribution";
  nav.innerHTML = '<i class="fa-solid fa-paper-plane"></i> Private File Distribution';
  const anchor = document.querySelector('.nav-item[data-page="library"]');
  (anchor?.parentElement || navHost).insertBefore(nav, anchor?.nextSibling || null);

  const page = document.createElement("section");
  page.className = "page";
  page.id = "page-distribution";
  page.innerHTML = `
    <div class="welcome"><div><h1>Private File Distribution</h1><p class="subtitle">Send files and online assessments to selected students only.</p></div></div>
    <div class="upload-layout">
      <div class="panel">
        <h3>New private distribution</h3>
        <p class="panel-subtitle">Files are stored privately. Only assigned students and the teacher can access them.</p>
        <form id="privateDistributionForm">
          <div class="form-grid">
            <div class="form-group full"><label for="privateFileTitle">Title *</label><input class="field" id="privateFileTitle" required maxlength="160" placeholder="e.g. Unit 5 Unit Test — Make-up assessment"></div>
            <div class="form-group full"><label for="privateFileDescription">Instructions (optional)</label><textarea class="field" id="privateFileDescription" rows="3" placeholder="Instructions for the selected students"></textarea></div>
            <div class="form-group"><label for="privateFileCategory">File type</label><select class="select" id="privateFileCategory"><option value="file">Ordinary file</option><option value="assessment">Assessment / online test</option></select></div>
            <div class="form-group"><label for="privateFileGrade">Filter students</label><select class="select" id="privateFileGrade"><option value="">All grades</option><option value="9">Grade 9</option><option value="11">Grade 11</option></select></div>
            <div class="form-group full"><label for="privateFileUpload">Choose file * (HTML tests supported)</label><input class="field" id="privateFileUpload" type="file" required><p class="hint">Maximum file size: 50 MB. HTML assessments open separately in an isolated browser context.</p></div>
            <div class="form-group"><label for="privateFileDue">Due date (optional)</label><input class="field" id="privateFileDue" type="datetime-local"></div>
            <div class="form-group"><label for="privateFileExpiry">Access expiry (optional)</label><input class="field" id="privateFileExpiry" type="datetime-local"></div>
          </div>
          <div class="form-group" style="margin-top:18px">
            <div style="display:flex;justify-content:space-between;align-items:center;gap:10px;flex-wrap:wrap"><label>Choose recipients *</label><div style="display:flex;gap:8px"><button class="btn btn-secondary" type="button" id="privateSelectVisible">Select filtered</button><button class="btn btn-secondary" type="button" id="privateClearSelection">Clear</button></div></div>
            <input class="field" id="privateStudentSearch" placeholder="Search student name or username..." style="margin:10px 0">
            <div id="privateStudentCount" class="hint">Loading students…</div>
            <div id="privateStudentPicker" style="max-height:300px;overflow:auto;border:1px solid var(--border);border-radius:12px;padding:8px"></div>
          </div>
          <div style="display:flex;justify-content:flex-end;margin-top:18px"><button class="btn btn-primary" id="privateDistributionSubmit" type="submit"><i class="fa-solid fa-paper-plane"></i> Send to selected students</button></div>
        </form>
      </div>
    </div>
    <div class="panel" style="margin-top:20px"><h3>Previously sent files</h3><div id="privateDistributionHistory" class="empty-state">Loading…</div></div>`;
  main.appendChild(page);

  nav.addEventListener("click", () => showPage());
  $("privateDistributionForm").addEventListener("submit", publishDistribution);
  $("privateFileGrade").addEventListener("change", renderStudentPicker);
  $("privateStudentSearch").addEventListener("input", renderStudentPicker);
  $("privateSelectVisible").addEventListener("click", () => {
    document.querySelectorAll("#privateStudentPicker input[type=checkbox]").forEach(input => input.checked = true);
    updateSelectionCount();
  });
  $("privateClearSelection").addEventListener("click", () => {
    document.querySelectorAll("#privateStudentPicker input[type=checkbox]").forEach(input => input.checked = false);
    updateSelectionCount();
  });
  $("privateStudentPicker").addEventListener("change", updateSelectionCount);
}

function showPage() {
  document.querySelectorAll(".page").forEach(el => el.classList.remove("active"));
  document.querySelectorAll(".nav-item[data-page]").forEach(el => el.classList.remove("active"));
  $("page-distribution").classList.add("active");
  $("privateDistributionNav").classList.add("active");
  const crumb = $("breadcrumbPage");
  if (crumb) crumb.textContent = "Private File Distribution";
  document.querySelector(".sidebar")?.classList.remove("open");
  loadHistory();
}

async function init() {
  ensureUI();
  if (!$("privateDistributionForm")) return;
  const { data: sessionData, error: sessionError } = await supabase.auth.getSession();
  if (sessionError) throw sessionError;
  const user = sessionData.session?.user;
  if (!user) return;
  const { data: profile, error } = await supabase.from("profiles").select("id,role").eq("id", user.id).single();
  if (error) throw error;
  if (profile?.role !== "teacher") {
    $("privateDistributionNav").remove();
    $("page-distribution").remove();
    return;
  }
  currentTeacher = user;
  const { data: rows, error: studentsError } = await supabase.from("profiles").select("id,display_name,username,grade").eq("role","student").order("display_name");
  if (studentsError) throw studentsError;
  students = rows || [];
  renderStudentPicker();
  await loadHistory();
}

function selectedIds() {
  return [...document.querySelectorAll("#privateStudentPicker input[type=checkbox]:checked")].map(el => el.value);
}
function updateSelectionCount() {
  const count = selectedIds().length;
  $("privateStudentCount").textContent = count + " student(s) selected · " + students.length + " total";
}
function renderStudentPicker() {
  const grade = $("privateFileGrade").value;
  const search = $("privateStudentSearch").value.trim().toLowerCase();
  const visible = students.filter(student =>
    (!grade || String(student.grade) === grade) &&
    (!search || (student.display_name || "").toLowerCase().includes(search) || (student.username || "").toLowerCase().includes(search))
  );
  const selected = new Set(selectedIds());
  $("privateStudentPicker").innerHTML = visible.length ? visible.map(student => `
    <label style="display:flex;align-items:center;gap:10px;padding:9px;border-radius:8px;cursor:pointer">
      <input type="checkbox" value="${esc(student.id)}" ${selected.has(student.id) ? "checked" : ""}>
      <span><strong>${esc(student.display_name || student.username || "Student")}</strong><small style="display:block;color:var(--muted)">@${esc(student.username)} · Grade ${esc(student.grade)}</small></span>
    </label>`).join("") : '<div class="empty-state">No students match this filter.</div>';
  updateSelectionCount();
}

async function publishDistribution(event) {
  event.preventDefault();
  const file = $("privateFileUpload").files?.[0];
  const recipients = selectedIds();
  const title = $("privateFileTitle").value.trim();
  if (!file || !title || !recipients.length) return toast("Choose a file and at least one recipient.", "error");
  if (file.size > MAX_FILE_SIZE) return toast("The file exceeds the 50 MB limit.", "error");
  const dueValue = $("privateFileDue").value;
  const expiryValue = $("privateFileExpiry").value;
  const dueAt = dueValue ? new Date(dueValue).toISOString() : null;
  const expiresAt = expiryValue ? new Date(expiryValue).toISOString() : null;
  if (dueAt && (Number.isNaN(Date.parse(dueAt)) || Date.parse(dueAt) <= Date.now())) return toast("The due date must be in the future.", "error");
  if (expiresAt && Date.parse(expiresAt) <= Date.now()) return toast("The expiry must be in the future.", "error");
  if (dueAt && expiresAt && Date.parse(expiresAt) < Date.parse(dueAt)) return toast("Access expiry cannot be earlier than the due date.", "error");
  const button = $("privateDistributionSubmit");
  button.disabled = true;
  button.textContent = "Uploading and assigning…";
  let path = null;
  let distributionId = null;
  try {
    const safeName = file.name.replace(/[^A-Za-z0-9._-]/g, "_").slice(-120) || "file";
    path = currentTeacher.id + "/" + crypto.randomUUID() + "-" + safeName;
    const { error: uploadError } = await supabase.storage.from(BUCKET).upload(path, file, {
      cacheControl: "300",
      contentType: /\.(html?|xhtml)$/i.test(file.name) ? "text/html" : (file.type || "application/octet-stream"),
      upsert: false
    });
    if (uploadError) throw uploadError;
    const { data: distribution, error: insertError } = await supabase.from("private_file_distributions").insert({
      title, description: $("privateFileDescription").value.trim(), file_path: path,
      file_name: file.name, mime_type: file.type || "application/octet-stream", file_size: file.size,
      category: $("privateFileCategory").value, grade: $("privateFileGrade").value ? Number($("privateFileGrade").value) : null,
      due_at: dueAt, expires_at: expiresAt, published: true, created_by: currentTeacher.id
    }).select("id").single();
    if (insertError) throw insertError;
    distributionId = distribution.id;
    const rows = recipients.map(student_id => ({ distribution_id: distributionId, student_id }));
    const { error: recipientError } = await supabase.from("private_file_recipients").insert(rows);
    if (recipientError) throw recipientError;
    $("privateDistributionForm").reset();
    renderStudentPicker();
    toast("File sent privately to " + recipients.length + " student(s).");
    await loadHistory();
  } catch (error) {
    if (distributionId) await supabase.from("private_file_distributions").delete().eq("id", distributionId);
    if (path) await supabase.storage.from(BUCKET).remove([path]);
    console.error("Private file distribution failed", error);
    toast(error.message || "Unable to send this file.", "error");
  } finally {
    button.disabled = false;
    button.innerHTML = '<i class="fa-solid fa-paper-plane"></i> Send to selected students';
  }
}

async function loadHistory() {
  if (!currentTeacher || !$("privateDistributionHistory")) return;
  const { data, error } = await supabase.from("private_file_distributions")
    .select("id,title,file_name,category,created_at,due_at,expires_at,private_file_recipients(student_id,viewed_at)")
    .order("created_at", { ascending: false }).limit(30);
  if (error) {
    $("privateDistributionHistory").textContent = "Unable to load history: " + error.message;
    return;
  }
  distributions = data || [];
  $("privateDistributionHistory").innerHTML = distributions.length ? distributions.map(item => {
    const total = item.private_file_recipients?.length || 0;
    const viewed = item.private_file_recipients?.filter(row => row.viewed_at).length || 0;
    return `<article style="padding:14px 4px;border-bottom:1px solid var(--border)"><div style="display:flex;justify-content:space-between;gap:12px;flex-wrap:wrap"><strong>${esc(item.title)}</strong><span class="tag">${item.category === "assessment" ? "Assessment" : "File"} · ${viewed}/${total} viewed</span></div><small style="color:var(--muted)">${esc(item.file_name)} · Sent ${new Date(item.created_at).toLocaleString()}</small>${item.due_at ? `<small style="display:block;color:var(--muted)">Due: ${new Date(item.due_at).toLocaleString()}</small>` : ""}</article>`;
  }).join("") : '<div class="empty-state">No files have been sent yet.</div>';
}

init().catch(error => { console.error(error); toast(error.message || "Private distribution could not load.", "error"); });
