import { supabase } from "./supabase.js";

const $ = id => document.getElementById(id);
let rows = [];
let teacher = null;
let loading = false;

function escapeHtml(value = "") {
  return String(value).replace(/[&<>"']/g, char => ({
    "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;"
  })[char]);
}

function notify(message, type = "success") {
  const container = $("toastContainer");
  if (container) {
    const toast = document.createElement("div");
    toast.className = "toast " + (type === "error" ? "error" : "success");
    toast.textContent = message;
    container.appendChild(toast);
    window.setTimeout(() => toast.remove(), 4500);
  } else {
    window.alert(message);
  }
}

function setBusy(button, busy, text) {
  if (!button) return;
  if (busy) {
    button.dataset.originalHtml = button.innerHTML;
    button.disabled = true;
    button.textContent = text;
  } else {
    button.disabled = false;
    if (button.dataset.originalHtml) {
      button.innerHTML = button.dataset.originalHtml;
      delete button.dataset.originalHtml;
    }
  }
}

async function ensureTeacher() {
  const { data, error } = await supabase.auth.getSession();
  if (error) throw error;
  const user = data?.session?.user;
  if (!user?.id) throw new Error("Your teacher session has expired. Please sign in again.");
  if (teacher?.id === user.id) return teacher;
  const { data: profile, error: profileError } = await supabase
    .from("profiles").select("id, role").eq("id", user.id).single();
  if (profileError) throw profileError;
  if (profile?.role !== "teacher") throw new Error("Teacher access could not be verified.");
  teacher = user;
  return teacher;
}

function gradeLabel(grade) {
  return grade === null || grade === undefined ? "Both Grades" : "Grade " + grade;
}

function render() {
  const container = $("announcementList");
  if (!container) return;
  const search = ($("announcementSearch")?.value || "").trim().toLowerCase();
  const grade = $("announcementGradeFilter")?.value || "";
  const status = $("announcementStatusFilter")?.value || "";
  const filtered = rows.filter(row => {
    const haystack = [row.title, row.message, row.announcement_type].join(" ").toLowerCase();
    const gradeMatch = !grade || String(row.grade ?? "all") === grade;
    const statusMatch = !status || (status === "published" ? row.published : !row.published);
    return haystack.includes(search) && gradeMatch && statusMatch;
  });
  if (!filtered.length) {
    container.innerHTML = '<div class="empty-state"><i class="fa-solid fa-bullhorn"></i>No announcements found.</div>';
    return;
  }
  container.innerHTML = filtered.map(row => `
    <article class="item-card">
      <div class="resource-card-top">
        <div class="file-icon"><i class="fa-solid fa-bullhorn"></i></div>
        <span class="tag ${row.published ? "published" : "draft"}">${row.published ? "Published" : "Draft"}</span>
      </div>
      <h3>${escapeHtml(row.title)}</h3>
      <div class="meta-row">
        <span class="tag">${escapeHtml(row.announcement_type || "general")}</span>
        <span class="tag">${gradeLabel(row.grade)}</span>
        ${row.priority && row.priority !== "normal" ? `<span class="tag ${escapeHtml(row.priority)}">${escapeHtml(row.priority)}</span>` : ""}
      </div>
      <div class="announcement-message">${escapeHtml(row.message || "")}</div>
      ${row.due_date ? `<p><i class="fa-regular fa-calendar"></i> Due: ${escapeHtml(row.due_date)}</p>` : ""}
      <p><i class="fa-regular fa-clock"></i> ${row.created_at ? new Date(row.created_at).toLocaleString() : ""}</p>
      <div class="card-actions">
        <button type="button" class="btn btn-light btn-small" data-ann-action="edit" data-id="${row.id}"><i class="fa-solid fa-pen"></i> Edit</button>
        <button type="button" class="btn ${row.published ? "btn-light" : "btn-success"} btn-small" data-ann-action="toggle" data-id="${row.id}">${row.published ? "Unpublish" : "Publish"}</button>
        <button type="button" class="btn btn-danger btn-small" data-ann-action="delete" data-id="${row.id}"><i class="fa-solid fa-trash"></i></button>
      </div>
    </article>`).join("");
}

async function loadAnnouncements() {
  const container = $("announcementList");
  if (!container) return false;
  if (loading) return false;
  loading = true;
  container.innerHTML = '<div class="empty-state"><i class="fa-solid fa-spinner fa-spin"></i> Loading announcements...</div>';
  try {
    const user = await ensureTeacher();
    const { data, error } = await supabase.from("announcements").select("*")
      .eq("created_by", user.id).order("created_at", { ascending: false });
    if (error) throw error;
    rows = Array.isArray(data) ? data : [];
    render();
    return true;
  } catch (error) {
    console.error("Announcement load failed:", error);
    container.innerHTML = `<div class="empty-state"><i class="fa-solid fa-triangle-exclamation"></i><p>Unable to load announcements.</p><p>${escapeHtml(error.message || "Please try again.")}</p><button class="btn btn-light btn-small" id="retryAnnouncementsBtn" type="button">Try again</button></div>`;
    return false;
  } finally {
    loading = false;
  }
}
window.loadAnnouncements = loadAnnouncements;

function openEditor(row = null) {
  const form = $("announcementForm");
  if (!form) return;
  form.reset();
  $("editingAnnouncementId").value = row?.id || "";
  $("announcementModalTitle").textContent = row ? "Edit Announcement" : "New Announcement";
  if (row) {
    $("announcementTitle").value = row.title || "";
    $("announcementType").value = row.announcement_type || "general";
    $("announcementGrade").value = row.grade == null ? "all" : String(row.grade);
    $("announcementDueDate").value = row.due_date ? String(row.due_date).slice(0, 10) : "";
    $("announcementPriority").value = row.priority || "normal";
    $("announcementMessage").value = row.message || "";
    $("announcementResourceUrl").value = row.resource_url || "";
  }
  $("announcementModal").classList.add("show");
}

async function save(published) {
  const user = await ensureTeacher();
  const title = $("announcementTitle").value.trim();
  const message = $("announcementMessage").value.trim();
  const type = $("announcementType").value;
  const gradeValue = $("announcementGrade").value;
  if (!title || !message || !type || !gradeValue) throw new Error("Please complete the announcement title, message and target grade.");
  const payload = {
    title, message, announcement_type: type,
    grade: gradeValue === "all" ? null : Number(gradeValue),
    due_date: $("announcementDueDate").value || null,
    priority: $("announcementPriority").value || "normal",
    resource_url: $("announcementResourceUrl").value.trim() || null,
    published, created_by: user.id
  };
  const editingId = $("editingAnnouncementId").value;
  let result;
  if (editingId) {
    result = await supabase.from("announcements").update(payload)
      .eq("id", editingId).eq("created_by", user.id).select("*").single();
  } else {
    result = await supabase.from("announcements").insert(payload).select("*").single();
  }
  if (result.error) throw result.error;
  if (!result.data?.id) throw new Error("The announcement was not returned after saving. Please refresh and check before retrying.");
  return result.data;
}

async function submitAnnouncement(event, published) {
  event.preventDefault();
  event.stopPropagation();
  const button = published ? $("publishAnnouncementBtn") : $("saveAnnouncementDraftBtn");
  if (button?.disabled) return;
  setBusy(button, true, published ? "Publishing..." : "Saving...");
  try {
    const saved = await save(published);
    if ($("announcementSearch")) $("announcementSearch").value = "";
    if ($("announcementGradeFilter")) $("announcementGradeFilter").value = "";
    if ($("announcementStatusFilter")) $("announcementStatusFilter").value = "";

    const refreshed = await loadAnnouncements();
    if (!refreshed) throw new Error("The announcement was saved, but the list could not refresh. Use Try again to reload it.");
    const visible = rows.some(row => row.id === saved.id);
    if (!visible) throw new Error("The announcement was saved, but it was not returned in your teacher list. Please refresh before trying again.");

    $("announcementModal")?.classList.remove("show");
    notify(published ? "Announcement published successfully." : "Announcement saved as a draft.");
  } catch (error) {
    console.error("Announcement save failed:", error);
    notify(error.message || "Could not save announcement.", "error");
  } finally {
    setBusy(button, false);
  }
}

function initialiseAnnouncementControls() {
  $("createAnnouncementBtn")?.addEventListener("click", event => {
    event.preventDefault();
    openEditor();
  });
  // Capture the form submit even if the main dashboard script has an unrelated
  // startup error; this prevents native form navigation/reloading the tab.
  $("announcementForm")?.addEventListener("submit", event => submitAnnouncement(event, true), true);
  $("saveAnnouncementDraftBtn")?.addEventListener("click", event => {
    event.preventDefault();
    event.stopPropagation();
    submitAnnouncement(event, false);
  });
  $("announcementSearch")?.addEventListener("input", render);
  $("announcementGradeFilter")?.addEventListener("change", render);
  $("announcementStatusFilter")?.addEventListener("change", render);
  $("announcementList")?.addEventListener("click", async event => {
    const retry = event.target.closest("#retryAnnouncementsBtn");
    if (retry) {
      event.preventDefault();
      loadAnnouncements();
      return;
    }
    const button = event.target.closest("[data-ann-action]");
    if (!button) return;
    const row = rows.find(item => String(item.id) === button.dataset.id);
    if (!row) return;
    try {
      if (button.dataset.annAction === "edit") {
        openEditor(row);
      } else if (button.dataset.annAction === "toggle") {
        const next = !row.published;
        if (!window.confirm(`Are you sure you want to ${next ? "publish" : "unpublish"} this announcement?`)) return;
        const user = await ensureTeacher();
        const { error } = await supabase.from("announcements").update({ published: next })
          .eq("id", row.id).eq("created_by", user.id);
        if (error) throw error;
        await loadAnnouncements();
        notify(next ? "Announcement published." : "Announcement unpublished.");
      } else if (button.dataset.annAction === "delete") {
        if (!window.confirm(`Delete "${row.title}"?`)) return;
        const user = await ensureTeacher();
        const { error } = await supabase.from("announcements").delete()
          .eq("id", row.id).eq("created_by", user.id);
        if (error) throw error;
        await loadAnnouncements();
        notify("Announcement deleted.");
      }
    } catch (error) {
      console.error("Announcement action failed:", error);
      notify(error.message || "Could not complete the announcement action.", "error");
    }
  });
}

if (document.readyState === "loading") {
  document.addEventListener("DOMContentLoaded", initialiseAnnouncementControls, { once: true });
} else {
  initialiseAnnouncementControls();
}
