function json(data,status=200){return new Response(JSON.stringify(data),{status,headers:{"Content-Type":"application/json","Cache-Control":"no-store"}});}
async function verifyTeacher(request,env){
  const token=(request.headers.get("Authorization")||"").replace(/^Bearer\\s+/i,"");
  if(!token)throw new Error("Please sign in again.");
  const headers={apikey:env.SUPABASE_ANON_KEY,Authorization:"Bearer "+token};
  const userResponse=await fetch(env.SUPABASE_URL+"/auth/v1/user",{headers});
  if(!userResponse.ok)throw new Error("Your session is invalid or expired.");
  const user=await userResponse.json();
  const profileResponse=await fetch(env.SUPABASE_URL+"/rest/v1/profiles?id=eq."+encodeURIComponent(user.id)+"&select=role",{headers});
  if(!profileResponse.ok)throw new Error("Unable to verify teacher permissions.");
  const profiles=await profileResponse.json();
  if(!profiles.length||profiles[0].role!=="teacher")throw new Error("Only teachers can use the student UI designer.");
}
function parseModelJSON(value){
  const cleaned=String(value||"").replace(/^\\uFEFF/,"").replace(/```json/gi,"").replace(/```/g,"").trim();
  const start=cleaned.indexOf("{");if(start<0)throw new Error("The AI returned an unreadable design.");
  let depth=0,inString=false,escaped=false,end=-1;
  for(let i=start;i<cleaned.length;i++){const ch=cleaned[i];if(inString){if(escaped)escaped=false;else if(ch==="\\\\")escaped=true;else if(ch==='"')inString=false;continue;}if(ch==='"')inString=true;else if(ch==="{")depth++;else if(ch==="}"&&--depth===0){end=i;break;}}
  if(end<0)throw new Error("The AI returned incomplete design data.");
  return JSON.parse(cleaned.slice(start,end+1));
}
const defaults={primary:"#294B79",secondary:"#A99BE8",accent:"#7CB9A5",background:"#EDF2F7",surface:"#FFFFFF",text:"#202A3B"};
const hex=(v,f)=>/^#[0-9a-f]{6}$/i.test(String(v||""))?String(v).toUpperCase():f;
const short=(v,f,n=90)=>String(v||f).trim().slice(0,n);
export async function onRequestPost({request,env}){
  try{
    if(!env.AI)throw new Error("Cloudflare Workers AI is not configured.");
    if(!env.SUPABASE_URL||!env.SUPABASE_ANON_KEY)throw new Error("Supabase configuration is missing.");
    await verifyTeacher(request,env);
    const body=await request.json();
    const grade=["9","11"].includes(String(body.grade))?String(body.grade):"9";
    const prompt=String(body.prompt||"").trim().slice(0,1800);
    if(prompt.length<8)throw new Error("Describe the student dashboard design you want (at least 8 characters).");
    const gradeContext=grade==="9"?"Grade 9 Biology, IGCSE level. Keep the established forest green, sage, cream and light-brown subject identity.":"Grade 11 Chemistry, IB Diploma level. Keep the established light blue, light grey, dark purple and muted-brown subject identity.";
    const system="You are a senior product designer designing a premium, accessible secondary-school learning dashboard. Return valid JSON only, with no markdown. Do not output HTML, JavaScript, CSS, URLs, scripts, or instructions. Preserve the product's existing features and information hierarchy. Respect the requested grade palette identity.";
    const user=`Create a concise visual design direction for the student dashboard based on this teacher prompt.

GRADE CONTEXT: ${gradeContext}
TEACHER DESIGN PROMPT: ${prompt}

Return exactly one JSON object with these keys:
{
 "concept_name":"short design concept name",
 "design_summary":"2 concise sentences describing the visual direction",
 "hero_title":"dashboard welcome headline",
 "hero_subtitle":"short supporting line",
 "navigation_style":"one of: compact, icon_rail, rounded_pills",
 "card_style":"one of: soft, elevated, glass",
 "background_style":"one of: calm, subtle_glow, layered",
 "density":"one of: balanced, spacious, compact",
 "radius":"one of: soft, rounded, pill",
 "typography_mood":"short phrase",
 "palette":{"primary":"#RRGGBB","secondary":"#RRGGBB","accent":"#RRGGBB","background":"#RRGGBB","surface":"#RRGGBB","text":"#RRGGBB"},
 "design_notes":["3 to 5 short practical visual notes"]
}
Use valid six-digit hex colours. Make the result coherent, readable, accessible and suitable for a real student portal. Do not remove or rename features. Do not invent student data or claim functionality.`;
    const result=await env.AI.run("@cf/meta/llama-3.3-70b-instruct-fp8-fast",{messages:[{role:"system",content:system},{role:"user",content:user}],max_tokens:1300,temperature:0.45});
    const raw=parseModelJSON(result?.response),p=raw.palette||{};
    const allowed=(v,list,f)=>list.includes(v)?v:f;
    return json({success:true,design:{
      concept_name:short(raw.concept_name,"Student dashboard concept",70),
      design_summary:short(raw.design_summary,"A refined student dashboard concept.",360),
      hero_title:short(raw.hero_title,"Welcome back!",70),
      hero_subtitle:short(raw.hero_subtitle,"Your next learning milestone starts here.",140),
      navigation_style:allowed(raw.navigation_style,["compact","icon_rail","rounded_pills"],"rounded_pills"),
      card_style:allowed(raw.card_style,["soft","elevated","glass"],"soft"),
      background_style:allowed(raw.background_style,["calm","subtle_glow","layered"],"calm"),
      density:allowed(raw.density,["balanced","spacious","compact"],"balanced"),
      radius:allowed(raw.radius,["soft","rounded","pill"],"rounded"),
      typography_mood:short(raw.typography_mood,"Clear, modern and friendly",80),
      palette:{primary:hex(p.primary,defaults.primary),secondary:hex(p.secondary,defaults.secondary),accent:hex(p.accent,defaults.accent),background:hex(p.background,defaults.background),surface:hex(p.surface,defaults.surface),text:hex(p.text,defaults.text)},
      design_notes:Array.isArray(raw.design_notes)?raw.design_notes.slice(0,5).map(x=>short(x,"",140)).filter(Boolean):[]
    }});
  }catch(error){return json({success:false,error:error.message||"AI design generation failed."},400);}
}