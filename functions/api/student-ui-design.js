function json(data,status=200){return new Response(JSON.stringify(data),{status,headers:{"Content-Type":"application/json","Cache-Control":"no-store"}});}
async function verifyTeacher(request,env){
  const token=(request.headers.get("Authorization")||"").replace(/^Bearer\s+/i,"");
  if(!token)throw new Error("Please sign in again.");
  const headers={apikey:env.SUPABASE_ANON_KEY,Authorization:"Bearer "+token};
  const userResponse=await fetch(env.SUPABASE_URL+"/auth/v1/user",{headers});
  if(!userResponse.ok)throw new Error("Your session is invalid or expired.");
  const user=await userResponse.json();
  const profileResponse=await fetch(env.SUPABASE_URL+"/rest/v1/profiles?id=eq."+encodeURIComponent(user.id)+"&select=role",{headers});
  if(!profileResponse.ok)throw new Error("Unable to verify teacher permissions.");
  const profiles=await profileResponse.json();
  if(!profiles.length||profiles[0].role!=="teacher")throw new Error("Only teachers can use the event tab designer.");
}
function parseModelJSON(value){
  const cleaned=String(value||"").replace(/^\uFEFF/,"").replace(/```json/gi,"").replace(/```/g,"").trim();
  const start=cleaned.indexOf("{");if(start<0)throw new Error("The AI returned an unreadable event design.");
  let depth=0,inString=false,escaped=false,end=-1;
  for(let i=start;i<cleaned.length;i++){const ch=cleaned[i];if(inString){if(escaped)escaped=false;else if(ch==="\\")escaped=true;else if(ch==='"')inString=false;continue;}if(ch==='"')inString=true;else if(ch==="{")depth++;else if(ch==="}"&&--depth===0){end=i;break;}}
  if(end<0)throw new Error("The AI returned incomplete event design data.");
  return JSON.parse(cleaned.slice(start,end+1));
}
const defaults={primary:"#155E75",secondary:"#0F766E",accent:"#F59E0B",background:"#071A2B",surface:"#102B3C",text:"#F8FAFC"};
const hex=(v,f)=>/^#[0-9a-f]{6}$/i.test(String(v||""))?String(v).toUpperCase():f;
const short=(v,f,n=100)=>String(v||f).trim().slice(0,n);
export async function onRequestPost({request,env}){
  try{
    if(!env.AI)throw new Error("Cloudflare Workers AI is not configured.");
    if(!env.SUPABASE_URL||!env.SUPABASE_ANON_KEY)throw new Error("Supabase configuration is missing.");
    await verifyTeacher(request,env);
    const body=await request.json();
    if(body.scope!=="student_events_tab")throw new Error("This designer is restricted to the student Events tab.");
    const audience=["9","11","shared"].includes(String(body.audience))?String(body.audience):"shared";
    const inspirationImage=typeof body.inspirationImage==="string"?body.inspirationImage:"";
    if(inspirationImage&&!/^data:image\\/(webp|png|jpeg);base64,[A-Za-z0-9+/=]+$/.test(inspirationImage))throw new Error("The inspiration image must be a WEBP, PNG or JPG data URL.");
    if(inspirationImage.length>5_600_000)throw new Error("The inspiration image is too large. Please keep it under 4 MB.");
    const prompt=String(body.prompt||"").trim().slice(0,1800);
    if(prompt.length<8)throw new Error("Describe the Events tab design you want (at least 8 characters).");
    const audienceContext=audience==="9"?"Grade 9 Biology students; retain an age-appropriate, readable event experience.":audience==="11"?"Grade 11 Chemistry students; retain a polished, mature event experience.":"A shared event experience for Grade 9 Biology and Grade 11 Chemistry students.";
    const system="You are a senior game UI art director and game-interface designer. Design ONLY a dedicated limited-time Events tab inside a secondary-school learning portal. Analyse the uploaded reference image for composition, visual hierarchy, graphic motifs, typography treatment, reward-track geometry, mission-card shapes, texture, decorative art and icon style—not just colours. Translate its design language into an original, age-appropriate and mobile-readable event experience. Never copy logos, characters or copyrighted artwork verbatim. Return valid JSON only. Never output HTML, JavaScript, CSS, URLs, scripts, student data or executable instructions.";
    const user="Design a distinctive student Events tab based on this teacher brief.\\n\\nSCOPE: ONLY the student Limited-Time Events tab. Do not redesign the portal dashboard or any other tab.\\nAUDIENCE: "+audienceContext+"\\nTEACHER DESIGN BRIEF: "+prompt+"\\n\\nThe Events tab is a free video-game-style reward pass: five mission objectives, a vertical or horizontal LVL 1–5 reward progression and a final LVL 6 exclusive avatar choice (one gender version only). Include event hero artwork direction, countdown, mission cards, reward tiles, collectible frame motifs and progress. The result must be an art-directed game event screen, not a recoloured school dashboard.\\n\\nReturn exactly one JSON object with keys: concept_name, design_summary, event_title, event_subtitle, layout_style, card_style, motif, palette, art_direction, graphic_motifs, reward_track_style, mission_card_style, design_notes. layout_style must be one of festival_celebration, futuristic_game, comic_action, ancient_ornate, nature_expedition, minimal_tech, dark_fantasy, academic_arcade. card_style must be one of soft, sharp, ornate. palette must contain primary, secondary, accent, background, surface and text as six-digit hex colours. art_direction must be a concise description of original hero/background artwork. graphic_motifs must be 3 to 5 short visual elements. reward_track_style must be one of vertical_rail, horizontal_tiers, branching_path, stacked_panels. mission_card_style must be one of objective_bounties, compact_contracts, illustrated_quests, holographic_panels. design_notes must contain 3 to 5 concise event-specific visual notes. Avoid generic dashboard layouts.";
    const userContent=[{type:"text",text:user}];
    if(inspirationImage)userContent.push({type:"image_url",image_url:{url:inspirationImage}});
    const result=await env.AI.run("@cf/meta/llama-4-scout-17b-16e-instruct",{messages:[{role:"system",content:system},{role:"user",content:userContent}],max_tokens:1450,temperature:0.45});
    const raw=parseModelJSON(result?.response),p=raw.palette||{};
    const allowed=(v,list,f)=>list.includes(v)?v:f;
    const layouts=["festival_celebration","futuristic_game","comic_action","ancient_ornate","nature_expedition","minimal_tech","dark_fantasy","academic_arcade"];
    return json({success:true,design:{
      concept_name:short(raw.concept_name,"Limited-time event concept",70),
      design_summary:short(raw.design_summary,"A distinctive event hub with missions and exclusive rewards.",360),
      event_title:short(raw.event_title,"THE CELESTIAL TRIALS",70),
      event_subtitle:short(raw.event_subtitle,"Complete five missions to earn an exclusive reward.",150),
      layout_style:allowed(raw.layout_style,layouts,"futuristic_game"),
      card_style:allowed(raw.card_style,["soft","sharp","ornate"],"sharp"),
      motif:short(raw.motif,"✦",8),
      palette:{primary:hex(p.primary,defaults.primary),secondary:hex(p.secondary,defaults.secondary),accent:hex(p.accent,defaults.accent),background:hex(p.background,defaults.background),surface:hex(p.surface,defaults.surface),text:hex(p.text,defaults.text)},
      art_direction:short(raw.art_direction,"A cinematic event environment with layered depth, dramatic lighting and original collectible artwork.",320),
      graphic_motifs:Array.isArray(raw.graphic_motifs)?raw.graphic_motifs.slice(0,5).map(x=>short(x,"",70)).filter(Boolean):[],
      reward_track_style:allowed(raw.reward_track_style,["vertical_rail","horizontal_tiers","branching_path","stacked_panels"],"vertical_rail"),
      mission_card_style:allowed(raw.mission_card_style,["objective_bounties","compact_contracts","illustrated_quests","holographic_panels"],"illustrated_quests"),
      design_notes:Array.isArray(raw.design_notes)?raw.design_notes.slice(0,5).map(x=>short(x,"",140)).filter(Boolean):[]
    }});
  }catch(error){return json({success:false,error:error.message||"Event design generation failed."},400);}
}