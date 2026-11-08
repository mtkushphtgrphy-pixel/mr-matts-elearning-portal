
import { supabase } from "./supabase.js";

const $ = id => document.getElementById(id);
const allowedTypes = ["quiz_completion","exam_completion","flashcard_reviews","topic_mastery","xp_earned","daily_participation","teacher_verified"];
const rewardTypes = ["xp","avatar_frame","helix","xp_boost","lootbox","avatar"];
let currentTeacher = null;
let eventRows = [];
let activeEventId = null;
let missionDrafts = [];
let rewardDrafts = {free:[],paid:[]};
let aiSuggestions = [];
let themeDraft = {};

function esc(value){return String(value??"").replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));}
function notify(message,type){const box=$("toastContainer");if(!box)return;const el=document.createElement("div");el.className="toast "+(type==="error"?"error":"success");el.textContent=message;box.appendChild(el);setTimeout(()=>el.remove(),4000);}
function dateLabel(value){if(!value)return "Date not set";return new Date(value).toLocaleString(undefined,{dateStyle:"medium",timeStyle:"short"});}
function setStatus(message,type){const el=$("eventEditorStatus");if(!el)return;el.textContent=message;el.className="events-status"+(type?" "+type:"");el.hidden=!message;}
function localDateTime(value){const d=value?new Date(value):new Date();const offset=d.getTimezoneOffset()*60000;return new Date(d.getTime()-offset).toISOString().slice(0,16);}
function blankReward(track,level){return {level,pass_track:track,reward_type:"xp",reward_value:"",required_bpxp:level*1000,reward_config:{}};}
function renderEventCards(){
 const host=$("eventsAdminList");if(!host)return;
 if(!eventRows.length){host.innerHTML='<div class="empty-state"><i class="fa-solid fa-calendar-star"></i>No events yet. Create your first limited-time event.</div>';return;}
 host.innerHTML=eventRows.map(e=>{
  const status=e.status==="published"?"live":e.status==="archived"?"archived":"draft";
  return '<article class="events-admin-card"><div class="events-admin-meta"><span class="events-admin-pill '+status+'">'+esc(e.status.toUpperCase())+'</span><span class="events-admin-pill">'+esc(e.grade_scope==="shared"?"Both grades":"Grade "+e.grade_scope)+'</span></div><h3>'+esc(e.title)+'</h3><p>'+esc(e.description||"No event description added.")+'</p><div class="events-admin-meta"><span class="events-admin-pill"><i class="fa-regular fa-calendar"></i>'+esc(dateLabel(e.starts_at))+'</span><span class="events-admin-pill"><i class="fa-regular fa-clock"></i>'+esc(dateLabel(e.ends_at))+'</span></div><div class="events-admin-actions"><button class="btn btn-light btn-small" data-event-edit="'+e.id+'" '+(!(e.pass_config&&Array.isArray(e.pass_config.tracks))?'disabled title="Legacy event records are preserved; create a new event for the eight-level pass."':'')+'><i class="fa-solid fa-pen"></i> '+(!(e.pass_config&&Array.isArray(e.pass_config.tracks))?'Legacy record':'Configure')+'</button><button class="btn btn-light btn-small" data-event-archive="'+e.id+'" '+(e.status==="archived"?'disabled':'')+'><i class="fa-solid fa-box-archive"></i> Archive</button></div></article>';
 }).join("");
 host.querySelectorAll("[data-event-edit]").forEach(b=>b.addEventListener("click",()=>openEvent(b.dataset.eventEdit)));
 host.querySelectorAll("[data-event-archive]").forEach(b=>b.addEventListener("click",()=>archiveEvent(b.dataset.eventArchive)));
}
async function loadEvents(){
 const host=$("eventsAdminList");if(host)host.innerHTML='<div class="empty-state"><i class="fa-solid fa-spinner fa-spin"></i>Loading events…</div>';
 const {data,error}=await supabase.from("limited_time_events").select("*").order("created_at",{ascending:false});
 if(error){console.error(error);if(host)host.innerHTML='<div class="empty-state">Could not load events: '+esc(error.message)+'</div>';return;}
 eventRows=data||[];renderEventCards();
}
function resetEditor(){
 activeEventId=null;missionDrafts=[];aiSuggestions=[];rewardDrafts={free:[],paid:[]};
 for(let i=1;i<=8;i++){rewardDrafts.free.push(blankReward("free",i));rewardDrafts.paid.push(blankReward("paid",i));}
 themeDraft={};
 $("eventEditorTitle").textContent="Create an event";
 $("eventTitle").value="";$("eventDescription").value="";$("eventGradeScope").value="shared";
 $("eventStartsAt").value=localDateTime(new Date(Date.now()+3600000));$("eventEndsAt").value=localDateTime(new Date(Date.now()+7*86400000));
 $("eventThemeName").value="";$("eventLayoutStyle").value="festival_celebration";$("eventArtDirection").value="";
 $("eventMotifs").value="";$("eventTypographyMood").value="";$("eventMissionDirection").value="";$("eventBattlePassDirection").value="";
 ["primary","secondary","accent","background","surface","text"].forEach((k,i)=>$( "eventColor_"+k).value=["#155e75","#0f766e","#f59e0b","#071a2b","#102b3c","#f8fafc"][i]);
 $("eventEditorStatus").hidden=true;$("eventReferenceImage").value="";$("eventReferenceImageStatus").textContent="PNG or WEBP · Maximum 5 MB. This reference is stored with the event for the visual design phase.";$("eventEditor").hidden=false;$("eventsListPanel").hidden=true;
 renderMissions();renderRewards();renderThemePreview();
}
async function openEvent(id){
 const event=eventRows.find(e=>e.id===id);if(!event)return;if(!(event.pass_config&&Array.isArray(event.pass_config.tracks))){notify("This event is preserved as a legacy record. Create a new event to use the eight-level Battle Pass.","error");return;}resetEditor();
 activeEventId=id;$("eventEditorTitle").textContent="Configure event";
 $("eventTitle").value=event.title||"";$("eventDescription").value=event.description||"";
 $("eventGradeScope").value=event.grade_scope||"shared";
 $("eventStartsAt").value=localDateTime(event.starts_at);$("eventEndsAt").value=localDateTime(event.ends_at);
 const t=event.theme_config||{};themeDraft=t;
 $("eventThemeName").value=t.theme_name||event.title||"";
 $("eventLayoutStyle").value=t.layout_style||"festival_celebration";
 $("eventArtDirection").value=t.art_direction||"";
 $("eventMotifs").value=Array.isArray(t.visual_motifs)?t.visual_motifs.join(", "):"";
 $("eventTypographyMood").value=t.typography_mood||"";
 $("eventMissionDirection").value=t.mission_ui_direction||"";
 $("eventBattlePassDirection").value=t.battle_pass_direction||"";
 $("eventReferenceImageStatus").textContent=t.reference_image_url?"Existing reference image saved. Choose a new image to replace it.":"PNG or WEBP · Maximum 5 MB. This reference is stored with the event for the visual design phase.";
 const palette=t.palette||{};
 ["primary","secondary","accent","background","surface","text"].forEach(k=>{if(/^#[0-9a-f]{6}$/i.test(palette[k]||""))$("eventColor_"+k).value=palette[k];});
 const [objectives,rewards]=await Promise.all([
  supabase.from("limited_time_event_objectives").select("*").eq("event_id",id).eq("is_battle_pass_mission",true).order("display_order"),
  supabase.from("limited_time_event_pass_rewards").select("*").eq("event_id",id).in("pass_track",["free","paid"]).order("pass_track").order("level")
 ]);
 if(objectives.error)throw objectives.error;if(rewards.error)throw rewards.error;
 missionDrafts=(objectives.data||[]).map(o=>({...o}));
 for(const track of ["free","paid"]){
  rewardDrafts[track]=Array.from({length:8},(_,i)=>{
   const found=(rewards.data||[]).find(r=>r.pass_track===track&&Number(r.level)===i+1);
   return found?{...found}:blankReward(track,i+1);
  });
 }
 renderMissions();renderRewards();renderThemePreview();
}
function addMission(data={}){
 if(missionDrafts.length>=5){notify("An event can contain a maximum of five missions.","error");return;}
 missionDrafts.push({title:data.title||"New mission",description:data.description||"",objective_type:allowedTypes.includes(data.objective_type)?data.objective_type:"quiz_completion",target:Number(data.target)||3,verification_mode:data.verification_mode||"automatic",mission_category:data.category||data.mission_category||"Challenge",difficulty:data.difficulty||"Medium",mission_period:data.mission_period||"weekly",bpxp_reward:Number(data.bpxp_reward)||({Easy:250,Medium:500,Hard:1000}[data.difficulty]||500),is_battle_pass_mission:true});
 renderMissions();
}
function renderMissions(){
 const host=$("eventsMissionList");if(!host)return;
 if(!missionDrafts.length){host.innerHTML='<div class="empty-state">No missions added yet. Add one manually or ask AI for suggestions.</div>';return;}
 host.innerHTML=missionDrafts.map((m,i)=>'<div class="events-mission-row" data-mission-index="'+i+'"><input type="checkbox" class="mission-approved" checked aria-label="Include mission '+(i+1)+'"><div class="mission-copy"><input class="mission-title" value="'+esc(m.title||"")+'" maxlength="120" aria-label="Mission title"><input class="mission-description" value="'+esc(m.description||"")+'" maxlength="500" placeholder="Student-facing instructions" aria-label="Mission description"></div><select class="mission-type" aria-label="Activity type">'+allowedTypes.map(t=>'<option value="'+t+'" '+(m.objective_type===t?"selected":"")+'>'+t.replaceAll("_"," ")+'</option>').join("")+'</select><select class="mission-period" aria-label="Mission frequency"><option value="daily" '+(m.mission_period==="daily"?"selected":"")+'>Daily</option><option value="weekly" '+(m.mission_period!=="daily"?"selected":"")+'>Weekly</option></select><input class="mission-target" type="number" min="1" max="100000" value="'+Number(m.target||1)+'" aria-label="Target"><input class="mission-bpxp" type="number" min="0" max="100000" value="'+Number(m.bpxp_reward||0)+'" aria-label="BPXP reward"><select class="mission-difficulty" aria-label="Difficulty"><option '+(m.difficulty==="Easy"?"selected":"")+' value="Easy">Easy</option><option '+(m.difficulty==="Medium"||!m.difficulty?"selected":"")+' value="Medium">Medium</option><option '+(m.difficulty==="Hard"?"selected":"")+' value="Hard">Hard</option></select><select class="mission-category" aria-label="Mission category"><option '+(m.mission_category==="Practice"?"selected":"")+' value="Practice">Practice</option><option '+(m.mission_category==="Mastery"?"selected":"")+' value="Mastery">Mastery</option><option '+(m.mission_category==="Participation"?"selected":"")+' value="Participation">Participation</option><option '+(m.mission_category==="Challenge"||!m.mission_category?"selected":"")+' value="Challenge">Challenge</option><option '+(m.mission_category==="Teacher task"?"selected":"")+' value="Teacher task">Teacher task</option></select><button class="mission-remove" type="button" data-remove-mission="'+i+'" title="Remove mission"><i class="fa-solid fa-xmark"></i></button></div>').join("");
 host.querySelectorAll("[data-remove-mission]").forEach(b=>b.addEventListener("click",()=>{missionDrafts.splice(Number(b.dataset.removeMission),1);renderMissions();}));
}
function readMissions(){
 return [...$("eventsMissionList").querySelectorAll(".events-mission-row")].filter(row=>row.querySelector(".mission-approved").checked).map(row=>({
  title:row.querySelector(".mission-title").value.trim(),description:row.querySelector(".mission-description").value.trim(),
  objective_type:row.querySelector(".mission-type").value,mission_period:row.querySelector(".mission-period").value,
  target:Number(row.querySelector(".mission-target").value),bpxp_reward:Number(row.querySelector(".mission-bpxp").value),
  verification_mode:row.querySelector(".mission-type").value==="teacher_verified"?"teacher":"automatic",
  mission_category:row.querySelector(".mission-category").value,difficulty:row.querySelector(".mission-difficulty").value,is_battle_pass_mission:true
 }));
}
function renderRewards(){
 for(const track of ["free","paid"]){
  const host=$("eventsRewards_"+track);if(!host)continue;
  host.innerHTML=rewardDrafts[track].map((r,i)=>'<div class="events-reward-level" data-track="'+track+'" data-level="'+(i+1)+'"><b>LEVEL '+(i+1)+'</b><label class="events-admin-hint">Reward type</label><select class="reward-type">'+rewardTypes.map(t=>'<option value="'+t+'" '+(r.reward_type===t?"selected":"")+'>'+t.replaceAll("_"," ")+'</option>').join("")+'</select><label class="events-admin-hint">Reward value</label><input class="reward-value" value="'+esc(r.reward_value||"")+'" placeholder="'+(r.reward_type==="avatar"?"choose_one_of_two":"e.g. 100")+'"><label class="events-admin-hint">Required BPXP</label><input class="reward-bpxp" type="number" min="0" value="'+Number(r.required_bpxp||0)+'"><label class="events-admin-hint">Extra config (avatar slugs / boost hours)</label><input class="reward-config" value="'+esc(r.reward_config?.choices?.join(", ")||r.reward_config?.duration_hours||"")+'" placeholder="Optional"></div>').join("");
  host.querySelectorAll(".events-reward-level").forEach(card=>{
   card.querySelector(".reward-type").addEventListener("change",()=>{const v=card.querySelector(".reward-type").value;card.querySelector(".reward-value").placeholder=v==="avatar"?"choose_one_of_two":v==="xp_boost"?"e.g. 2x": "e.g. 100";});
  });
 }
}
function readRewards(track){
 return [...$("eventsRewards_"+track).querySelectorAll(".events-reward-level")].map(card=>{
  const type=card.querySelector(".reward-type").value,value=card.querySelector(".reward-value").value.trim(),extra=card.querySelector(".reward-config").value.trim();
  let config={};
  if(type==="avatar")config.choices=extra.split(",").map(s=>s.trim()).filter(Boolean).slice(0,2);
  if(type==="xp_boost"){config.multiplier=2;config.duration_hours=Math.max(1,Number(extra)||3);config.excludes_achievement_xp=true;}
  return {level:Number(card.dataset.level),pass_track:track,reward_type:type,reward_value:value,required_bpxp:Number(card.querySelector(".reward-bpxp").value)||0,reward_config:config};
 });
}
function renderThemePreview(){
 const p={};["primary","secondary","accent","background","surface","text"].forEach(k=>p[k]=$("eventColor_"+k).value);
 const preview=$("eventThemePreview");if(preview){preview.style.background="radial-gradient(circle at 82% 15%,"+p.accent+" 0,transparent 32%),linear-gradient(125deg,"+p.background+","+p.primary+","+p.secondary+")";preview.style.color=p.text;preview.innerHTML="<strong>"+esc($("eventThemeName").value||$("eventTitle").value||"Event theme preview")+"</strong><small>"+esc($("eventLayoutStyle").value.replaceAll("_"," "))+" · "+esc($("eventMotifs").value||"Event motifs")+"</small>";}
}
function readTheme(){
 const palette={};["primary","secondary","accent","background","surface","text"].forEach(k=>palette[k]=$("eventColor_"+k).value);
 return {...themeDraft,theme_name:$("eventThemeName").value.trim()||$("eventTitle").value.trim(),layout_style:$("eventLayoutStyle").value,art_direction:$("eventArtDirection").value.trim(),visual_motifs:$("eventMotifs").value.split(",").map(s=>s.trim()).filter(Boolean),typography_mood:$("eventTypographyMood").value.trim(),mission_ui_direction:$("eventMissionDirection").value.trim(),battle_pass_direction:$("eventBattlePassDirection").value.trim(),palette};
}
async function generateEventPlan(){
 const title=$("eventTitle").value.trim();if(title.length<3){setStatus("Enter an event title first so the AI can create a relevant plan.","error");return;}
 const button=$("generateEventPlanBtn");button.disabled=true;button.innerHTML='<i class="fa-solid fa-spinner fa-spin"></i> Generating suggestions…';setStatus("AI is preparing eight mission ideas and an original event art direction. Nothing will be saved until you approve it.");
 try{
  const {data:{session},error}=await supabase.auth.getSession();if(error)throw error;if(!session)throw new Error("Your session has expired. Sign in again.");
  const response=await fetch("/api/event-design",{method:"POST",headers:{"Content-Type":"application/json","Authorization":"Bearer "+session.access_token},body:JSON.stringify({title,description:$("eventDescription").value.trim(),gradeScope:$("eventGradeScope").value,startsAt:new Date($("eventStartsAt").value).toISOString(),endsAt:new Date($("eventEndsAt").value).toISOString()})});
  const result=await response.json().catch(()=>({}));if(!response.ok||!result.success)throw new Error(result.error||"AI event design failed.");
  aiSuggestions=result.objectives||[];renderAiSuggestions();
  const t=result.theme||{};themeDraft={...themeDraft,...t,references:result.references||[]};
  $("eventThemeName").value=t.theme_name||title;$("eventLayoutStyle").value=t.layout_style||"festival_celebration";
  $("eventArtDirection").value=t.art_direction||"";$("eventMotifs").value=(t.visual_motifs||[]).join(", ");
  $("eventTypographyMood").value=t.typography_mood||"";$("eventMissionDirection").value=t.mission_ui_direction||"";$("eventBattlePassDirection").value=t.battle_pass_direction||"";
  const palette=t.palette||{};["primary","secondary","accent","background","surface","text"].forEach(k=>{if(/^#[0-9a-f]{6}$/i.test(palette[k]||""))$("eventColor_"+k).value=palette[k];});
  renderThemePreview();setStatus("AI created "+aiSuggestions.length+" suggestions and a theme. Review the missions below, select the ones you want, then add them to the event. Nothing has been published.","success");
 }catch(error){console.error(error);setStatus(error.message||"AI event plan could not be generated.","error");}
 finally{button.disabled=false;button.innerHTML='<i class="fa-solid fa-wand-magic-sparkles"></i> Generate AI suggestions';}
}
function renderAiSuggestions(){
 const host=$("eventAiSuggestions");if(!host)return;
 host.innerHTML=aiSuggestions.map((m,i)=>'<label class="events-ai-suggestion"><input type="checkbox" class="ai-mission-check" value="'+i+'"><span><strong>'+esc(m.title)+'</strong><p>'+esc(m.description)+'</p><small>'+esc(m.objective_type.replaceAll("_"," "))+' · target '+Number(m.target)+' · '+esc(m.difficulty)+' · '+esc(m.category)+'</small></span></label>').join("");
 $("eventAiReviewPanel").hidden=!aiSuggestions.length;
}
function addSelectedSuggestions(){
 const selected=[...$("eventAiSuggestions").querySelectorAll(".ai-mission-check:checked")].map(x=>aiSuggestions[Number(x.value)]);
 if(!selected.length){setStatus("Select at least one AI suggestion to add.","error");return;}
 if(missionDrafts.length+selected.length>5){setStatus("An event can have a maximum of five approved missions. Select fewer suggestions.","error");return;}
 selected.forEach(m=>addMission(m));$("eventAiReviewPanel").hidden=true;setStatus(selected.length+" mission suggestions added to your editable draft. Review and save when ready.","success");
}
async function uploadEventReference(eventId){
 const file=$("eventReferenceImage")?.files?.[0];if(!file)return;
 if(!["image/png","image/webp"].includes(file.type))throw new Error("Reference images must be PNG or WEBP.");
 if(file.size>5*1024*1024)throw new Error("Reference image must be 5 MB or smaller.");
 const extension=file.type==="image/webp"?"webp":"png";
 const path="event-references/"+eventId+"/inspiration."+extension;
 const {error:uploadError}=await supabase.storage.from("limited-event-art").upload(path,file,{upsert:true,contentType:file.type,cacheControl:"3600"});
 if(uploadError)throw uploadError;
 const {data}=supabase.storage.from("limited-event-art").getPublicUrl(path);
 themeDraft.reference_image_path=path;themeDraft.reference_image_url=data.publicUrl;
 const {error:updateError}=await supabase.from("limited_time_events").update({theme_config:readTheme()}).eq("id",eventId);
 if(updateError)throw updateError;
 $("eventReferenceImageStatus").textContent="Reference image uploaded and saved.";
}
async function saveEvent(publish){
 const title=$("eventTitle").value.trim(),starts=$("eventStartsAt").value,ends=$("eventEndsAt").value;
 if(title.length<3){setStatus("Event title must contain at least 3 characters.","error");return;}
 if(!starts||!ends||new Date(ends)<=new Date(starts)){setStatus("Choose a valid start and end time.","error");return;}
 const missions=readMissions();
 if(missions.length>5){setStatus("An event can contain no more than five approved missions.","error");return;}
 const free=readRewards("free"),paid=readRewards("paid");
 const freeHelixes=free.filter(r=>r.reward_type==="helix").reduce((n,r)=>n+(Number(r.reward_value)||0),0);
 const paidHelixes=paid.filter(r=>r.reward_type==="helix").reduce((n,r)=>n+(Number(r.reward_value)||0),0);
 if(freeHelixes>10||paidHelixes>25){setStatus("Helix rewards exceed the event caps: maximum 10 on the free track and 25 on the paid track.","error");return;}
 if(publish){
  if(missions.length!==5||!missions.some(m=>m.mission_period==="daily")||!missions.some(m=>m.mission_period==="weekly")){setStatus("Before publishing, approve exactly five missions, including at least one daily and one weekly mission.","error");return;}
  if([...free,...paid].some(r=>!r.reward_value)){setStatus("Before publishing, complete all eight free rewards and all eight paid rewards.","error");return;}
  if([...free,...paid].some(r=>r.reward_type==="avatar"&&r.reward_config.choices.length!==2)){setStatus("Avatar rewards must include exactly two avatar variant slugs in Extra config.","error");return;}
 }
 const button=$(publish?"publishEventBtn":"saveEventDraftBtn");button.disabled=true;setStatus("Saving event configuration…");
 try{
  const eventPayload={title,description:$("eventDescription").value.trim(),grade_scope:$("eventGradeScope").value,starts_at:new Date(starts).toISOString(),ends_at:new Date(ends).toISOString(),status:"draft",theme_config:readTheme(),free_helix_cap:10,paid_helix_cap:25,regular_xp_to_bpxp_percent:10,pass_completion_percent:80,pass_config:{tracks:["free","paid"],levels:8}};
  let eventId=activeEventId;
  if(eventId){
   // Temporarily return to draft so the published-event protection trigger allows teacher edits.
   const {error:pauseError}=await supabase.from("limited_time_events").update({status:"draft"}).eq("id",eventId);if(pauseError)throw pauseError;
   const {error}=await supabase.from("limited_time_events").update(eventPayload).eq("id",eventId);if(error)throw error;
   const {error:missionDeleteError}=await supabase.from("limited_time_event_objectives").delete().eq("event_id",eventId).eq("is_battle_pass_mission",true);if(missionDeleteError)throw missionDeleteError;
   const {error:rewardDeleteError}=await supabase.from("limited_time_event_pass_rewards").delete().eq("event_id",eventId).in("pass_track",["free","paid"]);if(rewardDeleteError)throw rewardDeleteError;
  }else{
   const {data,error}=await supabase.from("limited_time_events").insert({...eventPayload,created_by:currentTeacher.id}).select("id").single();if(error)throw error;eventId=data.id;activeEventId=eventId;
  }
  await uploadEventReference(eventId);
  if(missions.length){
   const rows=missions.map((m,i)=>({...m,event_id:eventId,display_order:i}));
   const {error}=await supabase.from("limited_time_event_objectives").insert(rows);if(error)throw error;
  }
  const rewardRows=[...free,...paid].filter(r=>r.reward_value).map(r=>({...r,event_id:eventId,objective_id:null}));
  if(rewardRows.length){const {error}=await supabase.from("limited_time_event_pass_rewards").insert(rewardRows);if(error)throw error;}
  if(publish){const {error}=await supabase.from("limited_time_events").update({status:"published"}).eq("id",eventId);if(error)throw error;}
  setStatus(publish?"Event published successfully.":"Draft saved successfully.", "success");
  notify(publish?"Event published.":"Event draft saved.");
  await loadEvents();
  if(publish){$("eventEditor").hidden=true;$("eventsListPanel").hidden=false;}
 }catch(error){console.error("Event save error",error);setStatus(error.message||"Could not save event.","error");}
 finally{button.disabled=false;}
}
async function archiveEvent(id){
 if(!confirm("Archive this event? Students will no longer be able to join it."))return;
 const {error}=await supabase.from("limited_time_events").update({status:"archived"}).eq("id",id);
 if(error){notify(error.message,"error");return;}notify("Event archived.");await loadEvents();
}
async function initialiseEvents(){
 const {data:{session},error}=await supabase.auth.getSession();if(error||!session)return;
 const {data:profile}=await supabase.from("profiles").select("role").eq("id",session.user.id).single();
 if(profile?.role!=="teacher")return;currentTeacher=session.user;
 await loadEvents();
 $("createEventBtn").addEventListener("click",resetEditor);
 $("cancelEventEditorBtn").addEventListener("click",()=>{$("eventEditor").hidden=true;$("eventsListPanel").hidden=false;});
 $("addEventMissionBtn").addEventListener("click",()=>addMission());
 $("generateEventPlanBtn").addEventListener("click",generateEventPlan);
 $("addSelectedAiMissionsBtn").addEventListener("click",addSelectedSuggestions);
 $("saveEventDraftBtn").addEventListener("click",()=>saveEvent(false));
 $("publishEventBtn").addEventListener("click",()=>saveEvent(true));
 ["eventThemeName","eventTitle","eventMotifs","eventLayoutStyle"].forEach(id=>$(id).addEventListener("input",renderThemePreview));
 ["primary","secondary","accent","background","surface","text"].forEach(k=>$("eventColor_"+k).addEventListener("input",renderThemePreview));
 $("refreshEventsBtn").addEventListener("click",loadEvents);
}
document.addEventListener("DOMContentLoaded",()=>{if($("page-events"))initialiseEvents().catch(e=>{console.error(e);notify("Event management could not be initialized.","error");});});
