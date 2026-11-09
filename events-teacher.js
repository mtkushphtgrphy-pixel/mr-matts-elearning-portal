
import { supabase } from "./supabase.js";

const $ = id => document.getElementById(id);
const allowedTypes = ["quiz_completion","exam_completion","flashcard_reviews","topic_mastery","xp_earned","daily_participation","teacher_verified"];
const rewardTypes = ["xp","lootbox","avatar_frame","helix","double_xp"];
let lootboxCatalog=[];let frameCatalog=[];let lootboxCatalogError="";let frameCatalogError="";
async function loadRewardCatalogs(){
 const [a,b]=await Promise.all([
  supabase.from("avatar_lootbox_catalog").select("chest_slug,chest_name,cost_xp").eq("is_active",true).order("display_order"),
  supabase.from("avatar_frames").select("slug,name,image_url,event_id").eq("is_active",true).order("display_order")
 ]);
 lootboxCatalogError=a.error?.message||"";frameCatalogError=b.error?.message||"";
 lootboxCatalog=a.error?[]:(a.data||[]);frameCatalog=b.error?[]:(b.data||[]);
 if(lootboxCatalogError)console.error("Lootbox catalog unavailable:",lootboxCatalogError);
 if(frameCatalogError)console.error("Avatar-frame catalog unavailable:",frameCatalogError);
 return [lootboxCatalogError,frameCatalogError].filter(Boolean);
}
let currentTeacher = null;
let eventRows = [];
let activeEventId = null;
let missionDrafts = [];
let rewardDrafts = {free:[],paid:[]};
let aiSuggestions = [];
let themeDraft = {};
let avatarArtworkDraft = {slug:null,name:"",description:"",maleUrl:"",femaleUrl:""};
let frameArtworkDraft = {slug:null,name:"",imageUrl:""};

function esc(value){return String(value??"").replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));}
function notify(message,type){const box=$("toastContainer");if(!box)return;const el=document.createElement("div");el.className="toast "+(type==="error"?"error":"success");el.textContent=message;box.appendChild(el);setTimeout(()=>el.remove(),4000);}
function dateLabel(value){if(!value)return "Date not set";return new Date(value).toLocaleString(undefined,{dateStyle:"medium",timeStyle:"short"});}
function setStatus(message,type){const el=$("eventEditorStatus");if(!el)return;el.textContent=message;el.className="events-status"+(type?" "+type:"");el.hidden=!message;}
function localDateTime(value){const d=value?new Date(value):new Date();const offset=d.getTimezoneOffset()*60000;return new Date(d.getTime()-offset).toISOString().slice(0,16);}
function blankReward(track,level,totalLevels=9){return {level,pass_track:track,reward_type:level===totalLevels?"avatar":"xp",reward_value:"",required_bpxp:level*1000,reward_config:{}};}
function premiumPassPriceForDays(days){
 if(days>=21)return 4.99;
 if(days>=14)return 2.99;
 return 1.99;
}
function calculatePassConfig(starts,ends,missions){
 const days=Math.max(1,Math.ceil((new Date(ends)-new Date(starts))/86400000)),weeks=Math.ceil(days/7),premium_pass_price=premiumPassPriceForDays(days);
 const daily=(missions||[]).filter(m=>m.mission_period==="daily").reduce((n,m)=>n+Math.max(0,Number(m.bpxp_reward??1000)),0)*days;
 const weekly=(missions||[]).filter(m=>m.mission_period==="weekly").reduce((n,m)=>n+Math.max(0,Number(m.bpxp_reward??1000)),0)*weeks;
 const available=daily+weekly,completion=Math.max(1000,Math.floor(available*.75/1000)*1000);
 return {duration_days:days,premium_pass_price,available_bpxp:available,completion_bpxp:completion,levels:Math.ceil(completion/1000),bonus_interval_bpxp:600,bonus_rewards:Math.floor(Math.max(0,available-completion)/600),regular_bonus:{chest:"basic",xp:4000},premium_bonus:{chest:"gold",xp:7500}};
}
function resizeRewardDrafts(levels){
 for(const track of ["free","paid"]){
  const prior=rewardDrafts[track]||[];
  rewardDrafts[track]=Array.from({length:levels},(_,i)=>prior[i]||blankReward(track,i+1,levels));
  rewardDrafts[track].forEach((r,i)=>{r.level=i+1;r.pass_track=track;r.required_bpxp=(i+1)*1000;if(i<levels-1&&r.reward_type==="avatar")Object.assign(r,blankReward(track,i+1,levels));});
  rewardDrafts[track][levels-1]={...rewardDrafts[track][levels-1],reward_type:"avatar",reward_value:avatarArtworkDraft.slug||rewardDrafts[track][levels-1].reward_value||""};
 }
}
function renderEventCards(){
 const host=$("eventsAdminList");if(!host)return;
 if(!eventRows.length){host.innerHTML='<div class="empty-state"><i class="fa-solid fa-calendar-star"></i>No events yet. Create your first limited-time event.</div>';return;}
 host.innerHTML=eventRows.map(e=>{
  const status=e.status==="published"?"live":e.status==="archived"?"archived":"draft";
  return '<article class="events-admin-card"><div class="events-admin-meta"><span class="events-admin-pill '+status+'">'+esc(e.status.toUpperCase())+'</span><span class="events-admin-pill">'+esc(e.grade_scope==="shared"?"Both grades":"Grade "+e.grade_scope)+'</span></div><h3>'+esc(e.title)+'</h3><p>'+esc(e.description||"No event description added.")+'</p><div class="events-admin-meta"><span class="events-admin-pill"><i class="fa-regular fa-calendar"></i>'+esc(dateLabel(e.starts_at))+'</span><span class="events-admin-pill"><i class="fa-regular fa-clock"></i>'+esc(dateLabel(e.ends_at))+'</span></div><div class="events-admin-actions"><button class="btn btn-light btn-small" data-event-edit="'+e.id+'"><i class="fa-solid fa-pen"></i> Configure</button><button class="btn btn-light btn-small" data-event-archive="'+e.id+'" '+(e.status==="archived"?'disabled':'')+'><i class="fa-solid fa-box-archive"></i> Archive</button><button class="btn btn-danger btn-small" data-event-delete="'+e.id+'"><i class="fa-solid fa-trash"></i> Delete</button></div></article>';
 }).join("");
 host.querySelectorAll("[data-event-edit]").forEach(b=>b.addEventListener("click",()=>openEvent(b.dataset.eventEdit).catch(e=>{console.error(e);setStatus("Could not open this event: "+(e.message||"unknown error"),"error");})));
 host.querySelectorAll("[data-event-archive]").forEach(b=>b.addEventListener("click",()=>archiveEvent(b.dataset.eventArchive)));
 host.querySelectorAll("[data-event-delete]").forEach(b=>b.addEventListener("click",()=>deleteEvent(b.dataset.eventDelete)));
}
async function loadEvents(){
 const host=$("eventsAdminList");if(host)host.innerHTML='<div class="empty-state"><i class="fa-solid fa-spinner fa-spin"></i>Loading events…</div>';
 const {data,error}=await supabase.from("limited_time_events").select("*").order("created_at",{ascending:false});
 if(error){console.error(error);if(host)host.innerHTML='<div class="empty-state">Could not load events: '+esc(error.message)+'</div>';return;}
 eventRows=data||[];renderEventCards();
}
function resetEditor(){
 activeEventId=null;missionDrafts=[];aiSuggestions=[];rewardDrafts={free:[],paid:[]};
 for(let i=1;i<=9;i++){rewardDrafts.free.push(blankReward("free",i,9));rewardDrafts.paid.push(blankReward("paid",i,9));}
 themeDraft={};avatarArtworkDraft={slug:null,name:"",description:"",maleUrl:"",femaleUrl:""};frameArtworkDraft={slug:null,name:"",imageUrl:""};
 $("eventEditorTitle").textContent="Create an event";$("saveEventDraftBtn").innerHTML='<i class="fa-solid fa-floppy-disk"></i> Save draft';
 $("eventTitle").value="";$("eventDescription").value="";$("eventGradeScope").value="shared";if($("eventPremiumPrice"))$("eventPremiumPrice").value="0";if($("eventPremiumPrice"))$("eventPremiumPrice").value="0";
 $("eventStartsAt").value=localDateTime(new Date(Date.now()+3600000));$("eventEndsAt").value=localDateTime(new Date(Date.now()+7*86400000));
 $("eventThemeName").value="";$("eventLayoutStyle").value="festival_celebration";$("eventArtDirection").value="";
 $("eventMotifs").value="";$("eventTypographyMood").value="";$("eventMissionDirection").value="";$("eventBattlePassDirection").value="";
 ["primary","secondary","accent","background","surface","text"].forEach((k,i)=>$("eventColor_"+k).value=["#155e75","#0f766e","#f59e0b","#071a2b","#102b3c","#f8fafc"][i]);
 $("eventEditorStatus").hidden=true;$("eventReferenceImage").value="";["eventAvatarMaleFile","eventAvatarFemaleFile","eventFrameFile"].forEach(id=>$(id).value="");$("eventAvatarName").value="";$("eventAvatarDescription").value="";$("eventFrameName").value="";setArtworkPreview("eventAvatarMalePreview","","Male avatar");setArtworkPreview("eventAvatarFemalePreview","","Female avatar");setArtworkPreview("eventFramePreview","","Frame");$("eventAvatarArtworkStatus").textContent="Upload both variants. The avatar remains locked until a student earns it.";$("eventFrameArtworkStatus").textContent="Optional. Upload a frame here, then select it in any Battle Pass reward slot.";$("eventReferenceImageStatus").textContent="PNG or WEBP · Maximum 5 MB. This reference is stored with the event for the visual design phase.";$("eventEditor").hidden=false;$("eventsListPanel").hidden=true;
 renderMissions();renderRewards();renderThemePreview();updatePassMathPreview();
}
async function openEvent(id){
 const event=eventRows.find(e=>e.id===id);if(!event)return;resetEditor();
 activeEventId=id;$("eventEditorTitle").textContent=event.status==="published"?"Manage live event":"Configure event";$("saveEventDraftBtn").innerHTML=event.status==="published"?'<i class="fa-solid fa-cloud-arrow-up"></i> Save live updates':'<i class="fa-solid fa-floppy-disk"></i> Save draft';
 $("eventTitle").value=event.title||"";$("eventDescription").value=event.description||"";
 $("eventGradeScope").value=event.grade_scope||"shared";
 $("eventStartsAt").value=localDateTime(event.starts_at);$("eventEndsAt").value=localDateTime(event.ends_at);if($("eventPremiumPrice"))$("eventPremiumPrice").value=Number(event.premium_pass_price||0).toFixed(2);if($("eventPremiumPrice"))$("eventPremiumPrice").value=Number(event.premium_pass_price||0).toFixed(2);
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
  supabase.from("limited_time_event_objectives").select("*").eq("event_id",id).order("display_order"),
  supabase.from("limited_time_event_pass_rewards").select("*").eq("event_id",id).in("pass_track",["free","paid"]).order("pass_track").order("level")
 ]);
 if(objectives.error)throw objectives.error;if(rewards.error)throw rewards.error;
 missionDrafts=(objectives.data||[]).map(o=>({...o}));
 for(const track of ["free","paid"]){
  rewardDrafts[track]=Array.from({length:Math.max(1,Number(event.pass_config?.levels)||9)},(_,i)=>{
   const found=(rewards.data||[]).find(r=>r.pass_track===track&&Number(r.level)===i+1);
   return found?{...found}:blankReward(track,i+1,Math.max(1,Number(event.pass_config?.levels)||9));
  });
 }
 renderMissions();renderRewards();renderThemePreview();updatePassMathPreview();
 try{await loadEventArtwork(id);}catch(artError){console.error("Event artwork could not be loaded:",artError);$("eventAvatarArtworkStatus").textContent="Avatar artwork could not be loaded: "+(artError.message||"unknown error");$("eventFrameArtworkStatus").textContent="Frame artwork could not be loaded: "+(artError.message||"unknown error");setStatus("The event missions and Battle Pass loaded, but its artwork could not be retrieved: "+(artError.message||"unknown error"),"error");}
 renderRewards();
}
function readMissionDraftRows(){
 return [...$("eventsMissionList").querySelectorAll(".events-mission-row")].map(row=>({
  id:row.dataset.missionId||null,title:row.querySelector(".mission-title").value.trim(),description:row.querySelector(".mission-description").value.trim(),
  objective_type:row.querySelector(".mission-type").value,mission_period:row.querySelector(".mission-period").value,
  target:Number(row.querySelector(".mission-target").value),bpxp_reward:Number(row.querySelector(".mission-bpxp").value),
  verification_mode:row.querySelector(".mission-type").value==="teacher_verified"?"teacher":"automatic",
  mission_category:row.querySelector(".mission-category").value,difficulty:row.querySelector(".mission-difficulty").value,
  is_battle_pass_mission:true,approved:row.querySelector(".mission-approved")?.checked??true
 }));
}
function addMission(data={}){
 // Capture the live form before rendering; otherwise edits disappear when a row is added.
 if($("eventsMissionList").querySelector(".events-mission-row"))missionDrafts=readMissionDraftRows(); missionDrafts.push({id:null,title:data.title||"New mission",description:data.description||"",objective_type:allowedTypes.includes(data.objective_type)?data.objective_type:"quiz_completion",target:Number(data.target)||3,verification_mode:data.verification_mode||"automatic",mission_category:data.category||data.mission_category||"Challenge",difficulty:data.difficulty||"Medium",mission_period:data.mission_period||"daily",bpxp_reward:Number(data.bpxp_reward)||1000,is_battle_pass_mission:true,approved:true});
 renderMissions();
}
function renderMissions(){
 const host=$("eventsMissionList");if(!host)return;
 if(!missionDrafts.length){host.innerHTML='<div class="empty-state">No missions yet. Start with a weekly mission, then add daily challenges whenever you need them.</div>';updatePassMathPreview();return;}
 host.innerHTML=missionDrafts.map((m,i)=>{
  const activeEvent=eventRows.find(e=>e.id===activeEventId);
  const eventHasStarted=Boolean(activeEvent&&new Date(activeEvent.starts_at).getTime()<=Date.now());
  const locked=Boolean(activeEvent?.status==="published"&&eventHasStarted&&m.id),dis=locked?"disabled":"";
  const schedule=m.mission_period==="daily"?"Daily":"Weekly";
  return '<article class="events-mission-row '+(locked?"is-live-locked":"")+'" data-mission-index="'+i+'" data-mission-id="'+esc(m.id||"")+'">'+
   '<div class="mission-card-head"><span class="mission-schedule-pill '+schedule.toLowerCase()+'">'+schedule+'</span>'+(locked?'<span class="mission-live-pill">Live · locked</span>':'<label class="mission-include"><input type="checkbox" class="mission-approved" '+(m.approved===false?'':'checked')+'><span>Include mission</span></label>')+
   (locked?'':'<button class="mission-remove" type="button" data-remove-mission="'+i+'" title="Remove mission"><i class="fa-solid fa-trash"></i></button>')+'</div>'+
   '<div class="mission-copy"><label>Mission title<input class="mission-title" value="'+esc(m.title||"")+'" maxlength="120" placeholder="e.g. Complete two Biology quizzes" '+dis+'></label><label>Student instructions<input class="mission-description" value="'+esc(m.description||"")+'" maxlength="500" placeholder="What should students do?" '+dis+'></label></div>'+
   '<div class="mission-settings">'+
   '<label>Activity<select class="mission-type" '+dis+'>'+allowedTypes.map(t=>'<option value="'+t+'" '+(m.objective_type===t?"selected":"")+'>'+t.replaceAll("_"," ")+'</option>').join("")+'</select></label>'+
   '<label>Schedule<select class="mission-period" '+dis+'><option value="daily" '+(m.mission_period==="daily"?"selected":"")+'>Daily</option><option value="weekly" '+(m.mission_period!=="daily"?"selected":"")+'>Weekly</option></select></label>'+
   '<label>Target<input class="mission-target" type="number" min="1" max="100000" value="'+Number(m.target||1)+'" '+dis+'></label>'+
   '<label>BPXP reward<input class="mission-bpxp" type="number" min="0" max="100000" value="'+Number(m.bpxp_reward||0)+'" '+dis+'></label>'+
   '<label>Difficulty<select class="mission-difficulty" '+dis+'><option '+(m.difficulty==="Easy"?"selected":"")+' value="Easy">Easy</option><option '+(m.difficulty==="Medium"||!m.difficulty?"selected":"")+' value="Medium">Medium</option><option '+(m.difficulty==="Hard"?"selected":"")+' value="Hard">Hard</option></select></label>'+
   '<label>Category<select class="mission-category" '+dis+'><option '+(m.mission_category==="Practice"?"selected":"")+' value="Practice">Practice</option><option '+(m.mission_category==="Mastery"?"selected":"")+' value="Mastery">Mastery</option><option '+(m.mission_category==="Participation"?"selected":"")+' value="Participation">Participation</option><option '+(m.mission_category==="Challenge"||!m.mission_category?"selected":"")+' value="Challenge">Challenge</option><option '+(m.mission_category==="Teacher task"?"selected":"")+' value="Teacher task">Teacher task</option></select></label>'+
   '</div></article>';
 }).join("");
 host.querySelectorAll("[data-remove-mission]").forEach(b=>b.addEventListener("click",()=>{missionDrafts=readMissionDraftRows();missionDrafts.splice(Number(b.dataset.removeMission),1);renderMissions();}));
 host.querySelectorAll("input,select").forEach(el=>el.addEventListener("input",updatePassMathPreview));
 updatePassMathPreview();
}

function updatePassMathPreview(){
 const host=$("eventPassMathPreview"),starts=$("eventStartsAt")?.value,ends=$("eventEndsAt")?.value;
 if(!host||!starts||!ends||new Date(ends)<=new Date(starts))return;
 const missions=readMissionDraftRows().filter(m=>m.approved!==false),cfg=calculatePassConfig(starts,ends,missions);
 const priceField=$("eventPremiumPrice");if(priceField)priceField.value=cfg.premium_pass_price.toFixed(2);
  host.textContent="Event duration: "+cfg.duration_days+" days · Premium Pass: $"+cfg.premium_pass_price.toFixed(2)+" · Estimated available BPXP: "+cfg.available_bpxp.toLocaleString()+" · Completion: "+cfg.completion_bpxp.toLocaleString()+" BPXP · "+cfg.levels+" levels · "+cfg.bonus_rewards+" bonus reward milestones (every 600 BPXP).";
}

function readMissions(){
 return readMissionDraftRows().filter(m=>m.approved!==false).map(({approved,...mission})=>mission);
}
function renderRewards(){
 for(const track of ["free","paid"]){
  const host=$("eventsRewards_"+track);if(!host)continue;
  host.innerHTML=rewardDrafts[track].map((r,i)=>{
   const level=i+1,locked=level===rewardDrafts[track].length;
   const opts=rewardTypes.map(t=>'<option value="'+t+'" '+(r.reward_type===t?"selected":"")+'>'+({xp:"XP",lootbox:"Lootbox",avatar_frame:"Avatar frame",helix:"Helix",double_xp:"Double XP boost"}[t])+'</option>').join("");
   let field="";
   if(locked)field='<div class="reward-avatar-choice"><strong>Exclusive avatar choice</strong><span>'+(avatarArtworkDraft.name?esc(avatarArtworkDraft.name)+" · Male or Female":"Upload the event avatar above to enable the two-avatar choice")+'</span></div>';
   else if(r.reward_type==="lootbox")field='<select class="reward-value"><option value="">Choose a lootbox…</option>'+(lootboxCatalog.length?"":'<option value="" disabled>No lootboxes available'+(lootboxCatalogError?' — '+esc(lootboxCatalogError):"")+'</option>')+lootboxCatalog.map(x=>'<option value="'+esc(x.chest_slug)+'" '+(r.reward_value===x.chest_slug?"selected":"")+'>'+esc(x.chest_name)+' · '+Number(x.cost_xp).toLocaleString()+' XP</option>').join("")+'</select>';
   else if(r.reward_type==="avatar_frame")field='<select class="reward-value"><option value="">Choose an avatar frame…</option>'+(frameCatalog.length?"":'<option value="" disabled>No frames available'+(frameCatalogError?' — '+esc(frameCatalogError):"")+'</option>')+frameCatalog.map(x=>'<option value="'+esc(x.slug)+'" '+(r.reward_value===x.slug?"selected":"")+'>'+esc(x.name)+(x.event_id?' · Event frame':'')+'</option>').join("")+'</select>';
   else field='<input class="reward-value" type="number" min="0" step="1" value="'+esc(r.reward_value||"")+'" placeholder="'+(r.reward_type==="double_xp"?"Duration in minutes":r.reward_type==="helix"?"Helix quantity":"XP amount")+'">';
   return '<div class="events-reward-level '+(locked?"is-avatar-milestone":"")+'" data-track="'+track+'" data-level="'+level+'"><div class="reward-level-heading"><b>LEVEL '+level+'</b>'+(locked?'<span>FINAL REWARD</span>':'')+'</div>'+(locked?'<input type="hidden" class="reward-type" value="avatar">':'<label class="events-admin-hint">Reward type</label><select class="reward-type">'+opts+'</select>')+'<label class="events-admin-hint">'+(locked?"Avatar reward":"Select reward")+'</label>'+field+'<label class="events-admin-hint">Required BPXP</label><input class="reward-bpxp" type="number" min="0" readonly value="'+Number(r.required_bpxp||0)+'"></div>';
  }).join("");
  host.querySelectorAll(".events-reward-level").forEach(card=>{const type=card.querySelector(".reward-type");if(type&&type.tagName==="SELECT")type.addEventListener("change",()=>{rewardDrafts[track]=readRewards(track);const level=Number(card.dataset.level),bpxp=card.querySelector(".reward-bpxp").value;rewardDrafts[track][level-1]={...blankReward(track,level),...rewardDrafts[track][level-1],reward_type:type.value,reward_value:"",required_bpxp:Number(bpxp)||0,reward_config:{}};renderRewards();});});
 }
}
function readRewards(track){
 return [...$("eventsRewards_"+track).querySelectorAll(".events-reward-level")].map(card=>{
  const level=Number(card.dataset.level),type=card.querySelector(".reward-type").value,field=card.querySelector(".reward-value"),value=field?String(field.value||"").trim():"";let config={};
  if(level===rewardDrafts[track].length){config.choices=avatarArtworkDraft.slug?[avatarArtworkDraft.slug+"_male",avatarArtworkDraft.slug+"_female"]:[];return {level,pass_track:track,reward_type:"avatar",reward_value:avatarArtworkDraft.slug||"",required_bpxp:Number(card.querySelector(".reward-bpxp").value)||0,reward_config:config};}
  if(type==="double_xp")config={multiplier:2,duration_minutes:Math.max(15,Number(value)||180),excludes_achievement_xp:true};
  return {level,pass_track:track,reward_type:type,reward_value:value,required_bpxp:Number(card.querySelector(".reward-bpxp").value)||0,reward_config:config};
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
 if(!selected.length){setStatus("Select at least one AI suggestion to add.","error");return;} selected.forEach(m=>addMission(m));$("eventAiReviewPanel").hidden=true;setStatus(selected.length+" mission suggestions added to your editable draft. Review and save when ready.","success");
}
function setArtworkPreview(id,url,label){
 const host=$(id);if(!host)return;
 host.innerHTML=url?'<img src="'+esc(url)+'" alt="'+esc(label)+' preview"><span>'+esc(label)+' preview</span>':'<span>'+esc(label)+' preview</span>';
}
function previewSelectedArtwork(inputId,previewId,label){
 const file=$(inputId)?.files?.[0];if(!file)return;
 if(!["image/png","image/webp"].includes(file.type)){notify("Artwork must be PNG or WEBP.","error");$(inputId).value="";return;}
 if(file.size>5*1024*1024){notify("Artwork must be 5 MB or smaller.","error");$(inputId).value="";return;}
 const reader=new FileReader();reader.onload=()=>setArtworkPreview(previewId,String(reader.result||""),label);reader.readAsDataURL(file);
}
async function uploadEventArtwork(eventId,kind,file){
 if(!file)return null;
 if(!["image/png","image/webp"].includes(file.type))throw new Error("Artwork must be PNG or WEBP.");
 if(file.size>5*1024*1024)throw new Error("Artwork must be 5 MB or smaller.");
 const ext=file.type==="image/webp"?"webp":"png",path="event-references/"+eventId+"/"+kind+"."+ext;
 const {error}=await supabase.storage.from("limited-event-art").upload(path,file,{upsert:true,contentType:file.type,cacheControl:"3600"});
 if(error)throw error;
 return supabase.storage.from("limited-event-art").getPublicUrl(path).data.publicUrl;
}
async function loadEventArtwork(eventId){
 avatarArtworkDraft={slug:null,name:"",description:"",maleUrl:"",femaleUrl:""};frameArtworkDraft={slug:null,name:"",imageUrl:""};
 const {data:rewardRows,error:rewardError}=await supabase.from("limited_time_event_rewards").select("character_slug").eq("event_id",eventId).limit(1);
 if(rewardError)throw rewardError;
 const slug=rewardRows?.[0]?.character_slug;
 if(slug){
  const [{data:character,error:characterError},{data:variants,error:variantsError}]=await Promise.all([
   supabase.from("avatar_characters").select("name,description").eq("slug",slug).maybeSingle(),
   supabase.from("avatar_character_variants").select("variant_code,asset_path").eq("character_slug",slug).eq("is_active",true)
  ]);
  if(characterError)throw characterError;if(variantsError)throw variantsError;
  avatarArtworkDraft={slug,name:character?.name||"",description:character?.description||"",maleUrl:variants?.find(v=>v.variant_code==="male")?.asset_path||"",femaleUrl:variants?.find(v=>v.variant_code==="female")?.asset_path||""};
 }
 const {data:frames,error:frameError}=await supabase.from("avatar_frames").select("slug,name,image_url").eq("event_id",eventId).eq("is_active",true).limit(1);
 if(frameError)throw frameError;
 if(frames?.[0])frameArtworkDraft={slug:frames[0].slug,name:frames[0].name,imageUrl:frames[0].image_url||""};
 $("eventAvatarName").value=avatarArtworkDraft.name;$("eventAvatarDescription").value=avatarArtworkDraft.description;$("eventFrameName").value=frameArtworkDraft.name;
 setArtworkPreview("eventAvatarMalePreview",avatarArtworkDraft.maleUrl,"Male avatar");setArtworkPreview("eventAvatarFemalePreview",avatarArtworkDraft.femaleUrl,"Female avatar");setArtworkPreview("eventFramePreview",frameArtworkDraft.imageUrl,"Frame");
 $("eventAvatarArtworkStatus").textContent=avatarArtworkDraft.slug?"Existing event avatar loaded. Upload either image to replace that variant.":"Upload both gender variants before publishing.";
 $("eventFrameArtworkStatus").textContent=frameArtworkDraft.slug?"Existing profile frame loaded. Upload a new image to replace it.":"Optional. Upload a frame here, then select it in any Battle Pass reward slot.";
}
async function saveEventArtwork(eventId,publish){
 const name=$("eventAvatarName").value.trim(),description=$("eventAvatarDescription").value.trim();
 const maleFile=$("eventAvatarMaleFile").files[0],femaleFile=$("eventAvatarFemaleFile").files[0];
 const maleUrl=await uploadEventArtwork(eventId,"avatar-male",maleFile)||avatarArtworkDraft.maleUrl;
 const femaleUrl=await uploadEventArtwork(eventId,"avatar-female",femaleFile)||avatarArtworkDraft.femaleUrl;
 if((maleFile||femaleFile)&&(!name||!maleUrl||!femaleUrl))throw new Error("Upload both male and female avatar designs and enter an avatar name before saving.");
 if(publish&&(!name||!maleUrl||!femaleUrl))throw new Error("Upload both male and female avatar designs and enter an avatar name before publishing.");
 if(name&&maleUrl&&femaleUrl){
  const {data:slug,error}=await supabase.rpc("save_limited_event_avatar",{p_event_id:eventId,p_name:name,p_description:description,p_male_asset_url:maleUrl,p_female_asset_url:femaleUrl});
  if(error)throw error;
  const {error:clearError}=await supabase.from("limited_time_event_rewards").delete().eq("event_id",eventId);if(clearError)throw clearError;
  const {error:rewardError}=await supabase.from("limited_time_event_rewards").insert({event_id:eventId,character_slug:slug});if(rewardError)throw rewardError;
  avatarArtworkDraft={slug,name,description,maleUrl,femaleUrl};
  $("eventAvatarArtworkStatus").textContent="Exclusive avatar artwork saved. Students will see silhouettes until unlocked.";
 }
 const frameFile=$("eventFrameFile").files[0],frameName=$("eventFrameName").value.trim();
 const frameUrl=await uploadEventArtwork(eventId,"avatar-frame",frameFile)||frameArtworkDraft.imageUrl;
 if(frameFile&&(!frameName||!frameUrl))throw new Error("Enter a frame name for the uploaded profile frame.");
 if(frameUrl&&frameName){
  const frameSlug="event_"+eventId.replaceAll("-","").slice(0,24)+"_frame";
  const {error}=await supabase.from("avatar_frames").upsert({slug:frameSlug,name:frameName,description:"Limited event profile avatar frame",border_color:"#D6A84F",glow_color:"#F5D58A",border_width_px:4,display_order:9000,is_active:true,image_url:frameUrl,event_id:eventId},{onConflict:"slug"});
  if(error)throw error;
  frameArtworkDraft={slug:frameSlug,name:frameName,imageUrl:frameUrl};
  
  await loadRewardCatalogs();renderRewards();$("eventFrameArtworkStatus").textContent="Profile frame saved. It is now available in the avatar-frame reward selector.";
 }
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
  const durationDays=Math.max(1,Math.ceil((new Date(ends)-new Date(starts))/86400000));
  if(durationDays<5){setStatus("Limited-time events must run for at least 5 days.","error");return;}
 const missions=readMissions(); let free=readRewards("free"),paid=readRewards("paid");
 const passConfig=calculatePassConfig(starts,ends,missions);
 rewardDrafts.free=free;rewardDrafts.paid=paid;
 resizeRewardDrafts(passConfig.levels);renderRewards();free=readRewards("free");paid=readRewards("paid");
 const freeHelixes=free.filter(r=>r.reward_type==="helix").reduce((n,r)=>n+(Number(r.reward_value)||0),0);
 const paidHelixes=paid.filter(r=>r.reward_type==="helix").reduce((n,r)=>n+(Number(r.reward_value)||0),0);
 if(freeHelixes>10||paidHelixes>25){setStatus("Helix rewards exceed the event caps: maximum 10 on the free track and 25 on the paid track.","error");return;}
 if(publish){
  if($("eventFrameFile").files[0]&&!$("eventFrameName").value.trim()){setStatus("Enter a name for the uploaded profile frame.","error");return;}
  if(!missions.some(m=>m.mission_period==="weekly")||!missions.some(m=>m.mission_period==="daily")){setStatus("Add at least one daily and one weekly mission before publishing.","error");return;}
  
  
 }
 const button=$(publish?"publishEventBtn":"saveEventDraftBtn");button.disabled=true;setStatus("Saving event configuration…");
 try{
  const existingEvent=eventRows.find(e=>e.id===activeEventId);const eventPayload={title,description:$("eventDescription").value.trim(),grade_scope:$("eventGradeScope").value,starts_at:new Date(starts).toISOString(),ends_at:new Date(ends).toISOString(),status:existingEvent?.status==="published"?"published":"draft",theme_config:readTheme(),free_helix_cap:10,paid_helix_cap:25,regular_xp_to_bpxp_percent:10,pass_completion_percent:75,premium_pass_price:passConfig.premium_pass_price,pass_config:{...passConfig,tracks:["free","paid"]}};
  let eventId=activeEventId;
  if(eventId){
   const {error}=await supabase.from("limited_time_events").update(eventPayload).eq("id",eventId);if(error)throw error;
   // Draft missions are updated; live missions are preserved and new missions are appended.
  }else{
   const {data,error}=await supabase.from("limited_time_events").insert({...eventPayload,created_by:currentTeacher.id}).select("id").single();if(error)throw error;eventId=data.id;activeEventId=eventId;
  }
  // Preserve unsaved reward form edits if frame upload causes the reward grid to rerender.
  rewardDrafts.free=free;rewardDrafts.paid=paid;
  await saveEventArtwork(eventId,publish);free=readRewards("free");paid=readRewards("paid");await uploadEventReference(eventId);
  // Persist dynamically sized tracks; repeatable bonus rewards are generated from pass_config.
  const objectiveRows=missions.map((m,i)=>({...m,display_order:i}));
  const rewardRows=[...free,...paid].map(({id,created_at,event_id,objective_id,...r})=>r);
  const {data:saveResult,error:saveError}=await supabase.rpc("save_limited_event_configuration",{
   p_event_id:eventId,p_objectives:objectiveRows,p_rewards:rewardRows,p_publish:publish
  });
  if(saveError)throw saveError;
  if(!saveResult?.success)throw new Error("The event configuration could not be confirmed as saved.");
  const {data:reloadedMissions,error:reloadMissionError}=await supabase.from("limited_time_event_objectives").select("*").eq("event_id",eventId).order("display_order");
  if(reloadMissionError)throw reloadMissionError;missionDrafts=reloadedMissions||[];renderMissions();
  const liveUpdate=!publish&&existingEvent?.status==="published";
  setStatus(publish?"Event published successfully.":liveUpdate?"Live event updated successfully.":"Draft saved successfully.", "success");
  notify(publish?"Event published.":liveUpdate?"Live event updated.":"Event draft saved.");
  await loadRewardCatalogs();
  await loadEvents();
  if(publish){$("eventEditor").hidden=true;$("eventsListPanel").hidden=false;}
 }catch(error){console.error("Event save error",error);setStatus(error.message||"Could not save event.","error");}
 finally{button.disabled=false;}
}
async function archiveEvent(id){
 const event=eventRows.find(row=>row.id===id);
 if(!event||event.status==="archived")return;
 if(!confirm('Archive "'+event.title+'"? Students will no longer be able to join it. Its exclusive avatars and reward records will remain available.'))return;
 const {error}=await supabase.from("limited_time_events").update({status:"archived"}).eq("id",id);
 if(error){notify(error.message,"error");return;}notify("Event archived. Exclusive avatars were kept.");await loadEvents();
}
async function deleteEvent(id){
 const event=eventRows.find(row=>row.id===id);if(!event)return;
 if(!confirm('PERMANENTLY DELETE "'+event.title+'"? This removes the event, its event data and its exclusive avatars. This cannot be undone.'))return;
 if(!currentTeacher?.email){notify("Your teacher account has no email available for password re-confirmation. Please contact the portal administrator.", "error");return;}
 const password=window.prompt("Re-enter your teacher account password to permanently delete this event:");
 if(password===null)return;
 if(!password){notify("Password is required. The event was not deleted.","error");return;}
 const button=document.querySelector('[data-event-delete="'+CSS.escape(id)+'"]');
 if(button){button.disabled=true;button.innerHTML='<i class="fa-solid fa-spinner fa-spin"></i> Verifying…';}
 try{
  const {data:authData,error:authError}=await supabase.auth.signInWithPassword({email:currentTeacher.email,password});
  if(authError||!authData?.user||authData.user.id!==currentTeacher.id)throw new Error("Teacher password could not be verified. The event was not deleted.");
  const {data,error}=await supabase.rpc("delete_limited_time_event",{p_event_id:id});
  if(error)throw error;
  if(!data?.success)throw new Error(data?.message||"The event deletion could not be confirmed.");
  notify("Event deleted. Its exclusive avatars were removed.");
  await loadEvents();
 }catch(error){console.error("Event deletion failed:",error);notify(error.message||"Could not delete event.","error");}
 finally{if(button){button.disabled=false;button.innerHTML='<i class="fa-solid fa-trash"></i> Delete';}}
}
async function initialiseEvents(){
 const {data:{session},error}=await supabase.auth.getSession();
 if(error)throw error;
 if(!session){const host=$("eventsAdminList");if(host)host.innerHTML='<div class="empty-state">Please sign in as a teacher to manage events.</div>';return;}
 const {data:profile,error:profileError}=await supabase.from("profiles").select("role").eq("id",session.user.id).single();
 if(profileError)throw profileError;
 if(profile?.role!=="teacher"){const host=$("eventsAdminList");if(host)host.innerHTML='<div class="empty-state">Teacher access is required to manage events.</div>';return;}
 currentTeacher=session.user;
 await loadEvents();
 const catalogErrors=await loadRewardCatalogs();
 if(catalogErrors.length)setStatus("Some reward selectors could not load. Events and missions remain available. "+catalogErrors.join(" · "),"error");
 $("createEventBtn").addEventListener("click",resetEditor);
 $("cancelEventEditorBtn").addEventListener("click",()=>{$("eventEditor").hidden=true;$("eventsListPanel").hidden=false;});

 $("generateEventPlanBtn").addEventListener("click",generateEventPlan);
 $("addSelectedAiMissionsBtn").addEventListener("click",addSelectedSuggestions);
 $("saveEventDraftBtn").addEventListener("click",()=>saveEvent(false));
 $("publishEventBtn").addEventListener("click",()=>saveEvent(true));
 ["eventThemeName","eventTitle","eventMotifs","eventLayoutStyle"].forEach(id=>$(id).addEventListener("input",renderThemePreview));
 ["primary","secondary","accent","background","surface","text"].forEach(k=>$("eventColor_"+k).addEventListener("input",renderThemePreview));
 $("eventStartsAt").addEventListener("change",updatePassMathPreview);$("eventEndsAt").addEventListener("change",updatePassMathPreview);$("refreshEventsBtn").addEventListener("click",loadEvents);$("eventAvatarMaleFile").addEventListener("change",()=>previewSelectedArtwork("eventAvatarMaleFile","eventAvatarMalePreview","Male avatar"));$("eventAvatarFemaleFile").addEventListener("change",()=>previewSelectedArtwork("eventAvatarFemaleFile","eventAvatarFemalePreview","Female avatar"));$("eventFrameFile").addEventListener("change",()=>previewSelectedArtwork("eventFrameFile","eventFramePreview","Frame"));
}
function bindMissionControls(){
 const controls=[
  ["addEventDailyMissionBtn","daily"],
  ["addEventWeeklyMissionBtn","weekly"]
 ];
 controls.forEach(([id,period])=>{
  const button=$(id);
  if(!button||button.dataset.missionClickBound==="true")return;
  button.dataset.missionClickBound="true";
  button.addEventListener("click",event=>{
   event.preventDefault();
   if(button.disabled)return;
   try{
    addMission({mission_period:period});
    const rows=$("eventsMissionList")?.querySelectorAll(".events-mission-row");
    const newest=rows?.[rows.length-1];
    if(newest){
     newest.scrollIntoView({behavior:"smooth",block:"nearest"});
     newest.querySelector(".mission-title")?.focus({preventScroll:true});
    }
   }catch(error){
    console.error("Could not add "+period+" mission:",error);
    setStatus("Could not add mission: "+(error.message||"unknown error"),"error");
    notify("Could not add mission. Please try again.","error");
   }
  });
 });
}
function startEventManager(){
 if(!$("page-events"))return;
 // Bind synchronously, before asynchronous auth/catalog requests; delegation survives board rerenders.
 bindMissionControls();
 initialiseEvents().catch(e=>{console.error("Event management initialization failed:",e);const host=$("eventsAdminList");if(host)host.innerHTML='<div class="empty-state">Event management could not start: '+esc(e.message||"unknown error")+'</div>';notify("Event management could not be initialized: "+(e.message||"unknown error"),"error");});
}
if(document.readyState==="loading")document.addEventListener("DOMContentLoaded",startEventManager,{once:true});else startEventManager();
