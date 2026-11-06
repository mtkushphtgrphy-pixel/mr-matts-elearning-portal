function json(data,status=200){
  return new Response(JSON.stringify(data),{status,headers:{"Content-Type":"application/json","Cache-Control":"no-store"}});
}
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
  if(!profiles.length||profiles[0].role!=="teacher")throw new Error("Only teachers can design limited-time events.");
}
function parseModelJSON(value){
  const cleaned=String(value||"").replace(/^\uFEFF/,"").replace(/```json/gi,"").replace(/```/g,"").trim();
  const start=cleaned.indexOf("{");if(start<0)throw new Error("The AI returned an unreadable event plan.");
  let depth=0,inString=false,escaped=false,end=-1;
  for(let i=start;i<cleaned.length;i++){
    const ch=cleaned[i];
    if(inString){if(escaped)escaped=false;else if(ch==="\\")escaped=true;else if(ch==='"')inString=false;continue;}
    if(ch==='"')inString=true;else if(ch==="{")depth++;else if(ch==="}"&&--depth===0){end=i;break;}
  }
  if(end<0)throw new Error("The AI returned incomplete event-plan data.");
  return JSON.parse(cleaned.slice(start,end+1));
}
const allowedTypes=["quiz_completion","exam_completion","flashcard_reviews","topic_mastery","xp_earned","daily_participation","teacher_verified"];
const fallbackPalette={primary:"#155e75",secondary:"#0f766e",accent:"#f59e0b",background:"#071a2b",surface:"#102b3c",text:"#f8fafc"};
function cleanHex(value,fallback){return /^#[0-9a-f]{6}$/i.test(String(value||""))?String(value):fallback;}
export async function onRequestPost({request,env}){
  try{
    if(!env.AI)throw new Error("Cloudflare Workers AI is not configured.");
    if(!env.SUPABASE_URL||!env.SUPABASE_ANON_KEY)throw new Error("Supabase configuration is missing.");
    await verifyTeacher(request,env);
    const body=await request.json();
    const title=String(body.title||"").trim().slice(0,120);
    const description=String(body.description||"").trim().slice(0,1200);
    const gradeScope=["shared","9","11"].includes(String(body.gradeScope))?String(body.gradeScope):"shared";
    const startsAt=new Date(body.startsAt),endsAt=new Date(body.endsAt);
    if(title.length<3)throw new Error("Enter an event title with at least three characters.");
    if(!Number.isFinite(startsAt.getTime())||!Number.isFinite(endsAt.getTime())||endsAt<=startsAt)throw new Error("Choose a valid event duration.");
    const durationDays=Math.max(1,Math.ceil((endsAt-startsAt)/86400000));
    const gradeText=gradeScope==="shared"?"Grade 9 Biology and Grade 11 Chemistry; design tasks that are fair to both groups and avoid subject-specific requirements.":gradeScope==="9"?"Grade 9 Biology (IGCSE level).":"Grade 11 Chemistry (IB Diploma level).";
    const prompt=`You are the live-event designer for a polished game-like learning portal. Create a coherent event plan from the title and description.

EVENT
Title: ${title}
Description: ${description||"No description supplied; infer the theme from the title."}
Audience: ${gradeText}
Duration: ${durationDays} days

OUTPUT EXACTLY 8 DIFFERENT OBJECTIVE SUGGESTIONS. The teacher will choose exactly 5.
Use only these objective_type values: quiz_completion, exam_completion, flashcard_reviews, topic_mastery, xp_earned, daily_participation, teacher_verified.
Each suggestion must map to a real portal activity. Do not invent app features, purchases, external games, or activities the portal cannot track. Include variety across learning, practice, mastery and participation where appropriate. Targets must be realistic for the event duration and grade. A teacher_verified objective must use verification_mode "teacher"; other objectives should usually use "automatic" or occasionally "both". Give each objective:
title (short, exciting mission name), description (clear student-facing instruction), objective_type, target (positive integer), verification_mode, category (Practice, Mastery, Participation, Challenge, or Teacher task), difficulty (Easy, Medium, or Hard).
Avoid duplicate objectives or duplicate objective types unless needed for a sensible variety.

ALSO CREATE AN ORIGINAL, EVENT-SPECIFIC UI ART DIRECTION. Do not just choose a generic gradient. Read the title and infer its cultural/seasonal/subject context. Describe distinctive motifs, composition, textures, icon style, typography mood, background treatment, and how the missions/battle-pass reward showcase should feel. It must be implementable with CSS and the event avatar artwork. Do not copy a named game or artist. Choose layout_style from this list based on the event: festival_celebration, futuristic_game, comic_action, ancient_ornate, nature_expedition, minimal_tech, dark_fantasy, academic_arcade.
Return a palette with six-digit hex values for primary, secondary, accent, background, surface, and text. Ensure readable contrast.
Create a concise web search query for finding battle-pass / mission-screen UI inspiration related to this exact event title, but do not instruct us to copy any design.

Return valid JSON only:
{
 "objectives":[{"title":"","description":"","objective_type":"quiz_completion","target":3,"verification_mode":"automatic","category":"Practice","difficulty":"Easy"}],
 "theme":{
  "theme_name":"",
  "layout_style":"festival_celebration",
  "art_direction":"",
  "visual_motifs":["",""],
  "texture_and_shapes":"",
  "typography_mood":"",
  "mission_ui_direction":"",
  "battle_pass_direction":"",
  "ui_reference_query":"",
  "palette":{"primary":"#155e75","secondary":"#0f766e","accent":"#f59e0b","background":"#071a2b","surface":"#102b3c","text":"#f8fafc"}
 }
}`;
    const result=await env.AI.run("@cf/meta/llama-3.3-70b-instruct-fp8-fast",{messages:[
      {role:"system",content:"You are an expert game live-operations UI designer and secondary-school learning challenge designer. Return valid JSON only. Never invent unsupported portal activities."},
      {role:"user",content:prompt}
    ],max_tokens:3500,temperature:0.35});
    const parsed=parseModelJSON(result?.response);
    if(!Array.isArray(parsed.objectives)||parsed.objectives.length<8)throw new Error("The AI did not return enough mission suggestions. Please try again.");
    const objectives=parsed.objectives.slice(0,8).map((o,i)=>{
      const type=allowedTypes.includes(o.objective_type)?o.objective_type:"quiz_completion";
      const mode=type==="teacher_verified"?"teacher":["automatic","teacher","both"].includes(o.verification_mode)?o.verification_mode:"automatic";
      return {
        id:"mission-"+(i+1),
        title:String(o.title||("Mission "+(i+1))).trim().slice(0,120),
        description:String(o.description||"Complete this event challenge.").trim().slice(0,500),
        objective_type:type,
        target:Math.max(1,Math.min(100000,Math.round(Number(o.target)||1))),
        verification_mode:mode,
        category:String(o.category||"Challenge").slice(0,40),
        difficulty:["Easy","Medium","Hard"].includes(o.difficulty)?o.difficulty:"Medium"
      };
    });
    const rawTheme=parsed.theme||{};
    const rawPalette=rawTheme.palette||{};
    const palette={
      primary:cleanHex(rawPalette.primary,fallbackPalette.primary),
      secondary:cleanHex(rawPalette.secondary,fallbackPalette.secondary),
      accent:cleanHex(rawPalette.accent,fallbackPalette.accent),
      background:cleanHex(rawPalette.background,fallbackPalette.background),
      surface:cleanHex(rawPalette.surface,fallbackPalette.surface),
      text:cleanHex(rawPalette.text,fallbackPalette.text)
    };
    const allowedLayouts=["festival_celebration","futuristic_game","comic_action","ancient_ornate","nature_expedition","minimal_tech","dark_fantasy","academic_arcade"];
    const theme={
      theme_name:String(rawTheme.theme_name||title).slice(0,100),
      layout_style:allowedLayouts.includes(rawTheme.layout_style)?rawTheme.layout_style:"festival_celebration",
      art_direction:String(rawTheme.art_direction||"An original event-specific visual identity.").slice(0,1200),
      visual_motifs:Array.isArray(rawTheme.visual_motifs)?rawTheme.visual_motifs.slice(0,8).map(x=>String(x).slice(0,80)):[],
      texture_and_shapes:String(rawTheme.texture_and_shapes||"Layered shapes and subtle texture.").slice(0,500),
      typography_mood:String(rawTheme.typography_mood||"Bold, readable display typography.").slice(0,300),
      mission_ui_direction:String(rawTheme.mission_ui_direction||"Clear mission cards with visible progress.").slice(0,500),
      battle_pass_direction:String(rawTheme.battle_pass_direction||"A dramatic central avatar reward showcase.").slice(0,500),
      ui_reference_query:String(rawTheme.ui_reference_query||title+" event game UI missions battle pass design").slice(0,240),
      palette
    };
    let references=[],searchConfigured=Boolean(env.BRAVE_SEARCH_API_KEY);
    if(searchConfigured){
      try{
        const searchUrl="https://api.search.brave.com/res/v1/web/search?q="+encodeURIComponent(theme.ui_reference_query)+"&count=6&search_lang=en";
        const searchResponse=await fetch(searchUrl,{headers:{"Accept":"application/json","X-Subscription-Token":env.BRAVE_SEARCH_API_KEY}});
        if(searchResponse.ok){
          const searchData=await searchResponse.json();
          references=(searchData.web?.results||[]).slice(0,6).map(x=>({
            title:String(x.title||"Design reference").slice(0,180),
            url:String(x.url||"").slice(0,1200),
            description:String(x.description||"").slice(0,420)
          })).filter(x=>/^https:\/\//i.test(x.url));
        }
      }catch(searchError){console.error("Event UI reference search failed:",searchError);}
    }
    return json({success:true,objectives,theme,references,searchConfigured,searchQuery:theme.ui_reference_query,source:"cloudflare-workers-ai"});
  }catch(error){
    console.error("Event design generation failed:",error);
    return json({success:false,error:error.message||"Could not generate the event plan."},400);
  }
}
