function json(data,status=200){return new Response(JSON.stringify(data),{status,headers:{"Content-Type":"application/json","Cache-Control":"no-store"}});}
function extractJSON(raw){
  const text=String(raw||"").replace(/```json/gi,"").replace(/```/g,"").trim();
  const start=text.indexOf("{");const end=text.lastIndexOf("}");
  if(start<0||end<start)throw new Error("AI returned an unreadable response. Please try again.");
  return JSON.parse(text.slice(start,end+1));
}
export async function onRequestPost({request,env}){
  try{
    if(!env.AI||!env.SUPABASE_URL||!env.SUPABASE_ANON_KEY)return json({error:"Brain Dump AI is not configured."},503);
    const token=(request.headers.get("Authorization")||"").replace(/^Bearer\s+/i,"");
    if(!token)return json({error:"Please sign in again."},401);
    const headers={apikey:env.SUPABASE_ANON_KEY,Authorization:"Bearer "+token,"Content-Type":"application/json"};
    const userResponse=await fetch(env.SUPABASE_URL+"/auth/v1/user",{headers});
    if(!userResponse.ok)return json({error:"Your session is invalid. Please sign in again."},401);
    const user=await userResponse.json();
    const profileResponse=await fetch(env.SUPABASE_URL+"/rest/v1/profiles?id=eq."+encodeURIComponent(user.id)+"&select=role,grade",{headers});
    if(!profileResponse.ok)return json({error:"Unable to verify your student profile."},403);
    const profiles=await profileResponse.json(),profile=profiles[0];
    if(!profile||profile.role!=="student"||![9,11].includes(Number(profile.grade)))return json({error:"Brain Dump guidance is available to enrolled students only."},403);
    const body=await request.json();
    const nodes=Array.isArray(body.nodes)?body.nodes.slice(0,40):[];
    const links=Array.isArray(body.links)?body.links.slice(0,60):[];
    if(!nodes.length)return json({error:"Add some concepts before asking for guidance."},400);
    if(String(body.unit||"").length>100||nodes.some(n=>typeof n.term!=="string"||n.term.length>90))return json({error:"The Brain Dump data is too large."},400);
    const quotaResponse=await fetch(env.SUPABASE_URL+"/rest/v1/rpc/consume_brain_dump_ai_request",{method:"POST",headers,body:"{}"});
    if(!quotaResponse.ok){const err=await quotaResponse.json().catch(()=>({}));return json({error:err.message||"You have reached today's AI guidance limit (5 requests)."},429);}
    const prompt=`You are a Socratic secondary science study coach for Grade ${profile.grade} ${body.subject||""}. The student is building a Brain Dump concept map about "${String(body.unit||"their topic").slice(0,100)}".
Classify each supplied concept into exactly one category: key-term, process, structure, relationship, example, definition. Do not invent concepts. Suggest at most 5 plausible connections between existing concepts. Suggestions are hypotheses for the student to evaluate; do not claim they are definitely correct. Give one short Socratic hint that asks the student to reason rather than revealing an answer. Never create or complete links.
Concepts: ${JSON.stringify(nodes.map(n=>({id:n.id,term:n.term,definition:n.definition||""})))}
Current student-made links: ${JSON.stringify(links.map(l=>({from:l.from,to:l.to,strength:l.strength,reason:l.reason||""})))}
Return JSON only:
{"categories":[{"id":"existing-id","category":"key-term"}],"suggestions":[{"from":"existing-id","to":"existing-id","why":"short reason to consider"}],"hint":"one guiding question"}
Ensure every id is from the supplied concepts. Categories must use the exact allowed values. Do not add answers or make links for the student.`;
    const result=await env.AI.run("@cf/meta/llama-3.1-8b-instruct",{messages:[{role:"system",content:"You are a careful Socratic science tutor. Output valid JSON only."},{role:"user",content:prompt}],max_tokens:900,temperature:0.25});
    const parsed=extractJSON(result.response);
    const ids=new Set(nodes.map(n=>n.id));
    const allowed=new Set(["key-term","process","structure","relationship","example","definition"]);
    const categories=(Array.isArray(parsed.categories)?parsed.categories:[]).filter(x=>ids.has(x.id)&&allowed.has(x.category));
    const suggestions=(Array.isArray(parsed.suggestions)?parsed.suggestions:[]).filter(x=>ids.has(x.from)&&ids.has(x.to)&&x.from!==x.to).slice(0,5).map(x=>({from:x.from,to:x.to,why:String(x.why||"").slice(0,240)}));
    return json({success:true,categories,suggestions,hint:String(parsed.hint||"Which two concepts could be connected, and what evidence supports that link?").slice(0,400),remainingToday:Math.max(0,5-Number(quotaResponse.headers.get("x-usage-count")||0))});
  }catch(error){console.error("Brain Dump guidance error:",error);return json({error:error.message||"Brain Dump guidance failed."},400);}
}
