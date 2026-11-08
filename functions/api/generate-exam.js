function json(data,status=200){return new Response(JSON.stringify(data),{status,headers:{"Content-Type":"application/json","Cache-Control":"no-store"}});}
async function db(env,path,options={}){
 const r=await fetch(env.SUPABASE_URL+path,{...options,headers:{apikey:env.SUPABASE_SERVICE_ROLE_KEY,Authorization:"Bearer "+env.SUPABASE_SERVICE_ROLE_KEY,"Content-Type":"application/json",...(options.headers||{})}});
 const raw=await r.text();let data;try{data=raw?JSON.parse(raw):null;}catch{data=raw;}
 if(!r.ok)throw new Error(data?.message||data?.error||"Database request failed.");return data;
}
async function authenticate(request,env){
 const token=(request.headers.get("Authorization")||"").replace(/^Bearer\s+/i,"");
 if(!token)throw new Error("Please sign in again.");
 const r=await fetch(env.SUPABASE_URL+"/auth/v1/user",{headers:{apikey:env.SUPABASE_ANON_KEY,Authorization:"Bearer "+token}});
 const raw=await r.text();
 if(!r.ok){
  let detail=null;try{detail=raw?JSON.parse(raw):null;}catch{}
  const message=detail?.msg||detail?.message||detail?.error_description||detail?.error;
  throw new Error(message||("Supabase could not verify this sign-in (HTTP "+r.status+"). Please refresh your session and try again."));
 }
 try{return raw?JSON.parse(raw):{};}catch{throw new Error("Supabase returned an invalid authentication response.");}
}
function extractJSON(result){
 const values=[result?.response,result?.output_text,result?.generated_text,result?.result?.response,result?.choices?.[0]?.message?.content,typeof result==="string"?result:null].filter(x=>typeof x==="string");
 for(const value of values){const cleaned=value.replace(/<think>[\s\S]*?<\/think>/gi,"").replace(/\x60{3}(?:json)?/gi,"").trim();const a=cleaned.indexOf("{"),b=cleaned.lastIndexOf("}");if(a>=0&&b>a){try{return JSON.parse(cleaned.slice(a,b+1));}catch{}}}
 throw new Error("The AI examiner returned an unreadable paper. Please try again.");
}
function cleanQuestion(q,i){
 if(!q||!["mcq","short_answer"].includes(q.type)||typeof q.prompt!=="string"||!q.prompt.trim()||typeof q.answer!=="string"||!q.answer.trim())throw new Error("The AI returned an incomplete question. Please generate the paper again.");
 const marks=Math.max(1,Math.min(10,Number(q.marks)||1));let options=[],answerValue="";
 if(q.type==="mcq"){
  if(!q.options||typeof q.options!=="object")throw new Error("The AI returned an invalid multiple-choice question. Please try again.");
  const rawOptions=Array.isArray(q.options)?q.options:(q.options&&typeof q.options==="object"?["A","B","C","D"].map(letter=>q.options[letter]??q.options[letter.toLowerCase()]):[]);
  if(rawOptions.length!==4)throw new Error("The AI returned an incomplete set of four answer choices. Please try again.");
  options=rawOptions.map((o,i)=>{
   const letter=["A","B","C","D"][i];
   let text=typeof o==="string"?o:(o&&typeof o==="object"?(o.text??o.option_text??o.option??o.content??o.description??o.label??""):"");
   text=String(text??"").trim().replace(/^[A-D][.)、:]\s*/i,"");
   if(o&&typeof o==="object"&&/^[A-D]$/.test(String(o.label||"").trim())&&o.text)text=String(o.text).trim().replace(/^[A-D][.)、:]\s*/i,"");
   return {value:letter,label:text};
  });
  const normalizeChoice=value=>String(value??"").normalize("NFKC").replace(/[\u2018\u2019]/g,"'").replace(/[\u201C\u201D]/g,'"').replace(/\s+/g," ").trim().toLowerCase();
  if(options.some(o=>!o.label)||new Set(options.map(o=>normalizeChoice(o.label))).size!==4)throw new Error("The AI returned duplicate or incomplete answer choices. Please try again.");
  const letters=["A","B","C","D"];
  const answerTextIndex=options.findIndex(o=>normalizeChoice(o.label)===normalizeChoice(q.answer));
  const suppliedAnswerIndex=letters.indexOf(String(q.answer_value||"").trim().toUpperCase());
  // The model sometimes returns the correct letter and answer text with minor formatting
  // differences, or gives a stale letter. Prefer an exact answer-text match when available;
  // otherwise use a valid answer letter and canonicalise the private key to that option.
  const resolvedAnswerIndex=answerTextIndex>=0?answerTextIndex:suppliedAnswerIndex;
  if(resolvedAnswerIndex<0)throw new Error("The AI did not identify a valid correct multiple-choice option. Please try again.");
  answerValue=letters[resolvedAnswerIndex];
  q.answer=options[resolvedAnswerIndex].label;
 }
 const criteria=Array.isArray(q.marking_criteria)?q.marking_criteria.map(String).filter(Boolean):[];
 if(q.type==="short_answer"&&!criteria.length)throw new Error("A written question was missing its marking points. Please try again.");
 let table=null;
 if(q.table&&typeof q.table==="object"){
  const headers=Array.isArray(q.table.headers)?q.table.headers.map(x=>String(x??"").trim()).slice(0,8):[];
  const rows=Array.isArray(q.table.rows)?q.table.rows.slice(0,20).map(row=>Array.isArray(row)?row.slice(0,8).map(x=>String(x??"")):[]):[];
  if(headers.length>=2&&rows.length&&rows.every(row=>row.length===headers.length)){
   table={caption:String(q.table.caption||"").slice(0,240),headers,rows};
  }
 }
 const visuals=Array.isArray(q.visuals)?q.visuals.slice(0,3).map(v=>{
  if(!v||typeof v!=="object")return null;
  const type=String(v.type||"").toLowerCase();
  if(type==="image"&&typeof v.url==="string"&&/^https:\/\//i.test(v.url)){
   return {type:"image",url:v.url.slice(0,2000),alt:String(v.alt||"Question illustration").slice(0,240),caption:String(v.caption||"").slice(0,240)};
  }
  if(type==="graph"&&Array.isArray(v.data)){
   const data=v.data.slice(0,16).filter(p=>p&&Number.isFinite(Number(p.y))).map(p=>({x:String(p.x??""),y:Number(p.y)}));
   if(data.length>=2)return {type:"graph",title:String(v.title||"").slice(0,180),x_label:String(v.x_label||"").slice(0,100),y_label:String(v.y_label||"").slice(0,100),data};
  }
  if(type==="diagram"&&Array.isArray(v.nodes)){
   const nodes=v.nodes.slice(0,8).map(x=>String(x??"").slice(0,100)).filter(Boolean);
   if(nodes.length>=2)return {type:"diagram",title:String(v.title||"").slice(0,180),nodes};
  }
  return null;
 }).filter(Boolean):[];
 return {position:i+1,type:q.type,prompt:q.prompt.trim(),topic:String(q.topic||"Mixed syllabus"),question_style:String(q.question_style||"Structured response"),marks,options,table,visuals,answer:q.answer.trim(),answer_value:answerValue,accepted_answers:Array.isArray(q.accepted_answers)?q.accepted_answers.map(String):[],marking_criteria:criteria,explanation:String(q.explanation||"")};
}
export async function onRequestPost({request,env}){
 let attemptId=null;
 try{
  if(!env.AI)throw new Error("Cloudflare Workers AI binding AI is not configured.");
  if(!env.SUPABASE_URL||!env.SUPABASE_ANON_KEY||!env.SUPABASE_SERVICE_ROLE_KEY)throw new Error("AI examination generation is not configured on the server.");
  const user=await authenticate(request,env);
  const profiles=await db(env,"/rest/v1/profiles?id=eq."+encodeURIComponent(user.id)+"&select=id,role,grade");
  if(!profiles?.length||profiles[0].role!=="student")throw new Error("A student account is required.");
  const grade=Number(profiles[0].grade);if(![9,11].includes(grade))throw new Error("AI exam generation is available for Grade 9 and Grade 11 only.");
  const body=await request.json();const count=Math.max(5,Math.min(20,Number(body.questionCount)||10));
  const duration=body.durationSeconds===null?null:Math.max(60,Math.min(14400,Number(body.durationSeconds)||3600));
  const topics=Array.isArray(body.topics)?body.topics.map(x=>String(x).trim()).filter(Boolean).slice(0,7):[];
  const difficulty=["mixed","easy","standard","challenging"].includes(body.difficulty)?body.difficulty:"mixed";
  const subject=grade===9?"biology":"chemistry",style=grade===9?"IGCSE":"IB";
  const brief=grade===9
   ?"Create an original Cambridge IGCSE Biology-style paper for Grade 9. Use command words precisely: state, name, define, describe, explain, compare, suggest, predict, calculate and evaluate. Include biological application, experimental methods, variables, results tables and data interpretation where appropriate. Use accurate terminology, units and realistic mark allocations. Mix Core foundations with appropriately demanding Extended-style reasoning. Do not claim this is an official paper or reproduce copyrighted past-paper questions."
   :"Create an original IB Diploma Programme Chemistry examination for Grade 11, closely aligned with the assessment literacy, structure and cognitive demand of IB Chemistry past-paper practice, while using entirely original scenarios, data and wording. Include a deliberate blend of Paper 1A-style four-option multiple-choice items and Paper 2-style structured questions with labelled subparts and mark allocations. Use authentic IB command terms precisely: state, outline, describe, explain, distinguish, compare, determine, calculate, deduce, predict, suggest, construct and evaluate. Prioritise application in unfamiliar contexts, interpretation of experimental data, analysis of graphs and tables, balanced chemical equations, symbolic and particulate representations, quantitative calculations, significant figures, units, uncertainty, practical techniques, variables, limitations and justified conclusions. Questions should test understanding and transfer, not simple recall. Build plausible distractors around common chemistry misconceptions. Use concise examination-style wording, clear stimulus material, realistic data and marks that correspond to the work required. Include a suitable range of accessible SL-level foundations and challenging HL-style reasoning only where appropriate to the selected grade/topic and difficulty. Do not claim this is an official IB paper, and do not copy, paraphrase closely or reconstruct any protected IB past-paper question, dataset or markscheme.";
  const prompt = [
    "You are a senior examination-paper setter and marking-scheme author.",
    brief,
    "SETTINGS: Subject " + subject + "; Grade " + grade + "; requested topics: " + (topics.join(", ") || "broad syllabus coverage") + "; difficulty: " + difficulty + "; exactly " + count + " questions.",
    topics.length ? "TOPIC RESTRICTION: Every question must directly assess one or more of these requested topics only: " + topics.join(", ") + ". Do not drift into unrelated syllabus areas. Use the topic name on every question and distribute questions across the requested topics as evenly as practical." : "TOPIC SELECTION: No specific topics were supplied, so sample broadly across the appropriate grade-level syllabus.",
    "Create original exam questions, not generic trivia. Use realistic progression and varied mark values from 1 to 6. At least 40 percent must require application, interpretation, calculation, explanation or reasoning rather than simple recall. Use roughly 20 to 30 percent multiple-choice questions and the remainder structured written responses. Written questions may contain labelled subparts (a), (b), (c) in one prompt. Every question must be self-contained with all scenarios, data, units and assumptions included. When a question needs data, return it in the separate table field as structured headers and rows, not as SQL, JSON, or a markdown table embedded in the prompt. Use visuals where they genuinely improve the question: a graph must contain numeric x/y data; a simple process or labelled concept diagram may use a diagram with ordered nodes; use an image only when you can provide a real, publicly accessible HTTPS image URL and accurate alt text. Never invent image URLs and never refer to a missing visual. MCQs must have exactly four plausible distinct options and one correct answer. Written questions need explicit creditworthy marking points and accepted equivalents. Marks must reflect the marking points. Never leak answers into prompts.",
    "Return one valid JSON object with a questions array containing exactly " + count + " objects. Each object must include type (mcq or short_answer), topic, question_style, prompt, options, table, visuals, answer_value, answer, accepted_answers, marking_criteria, explanation and marks. table must be null or {caption,headers,rows}; each row must have exactly the same number of cells as headers. visuals must be an array of zero to three objects: {type:'graph',title,x_label,y_label,data:[{x,y}]} for a graph; {type:'diagram',title,nodes:[...]} for a simple labelled process/concept diagram; or {type:'image',url,alt,caption} only for a real HTTPS image URL you know is valid. For every MCQ, options must be exactly four objects in this format: {value:'A',text:'the complete actual answer option'}, then B, C and D. The text field must contain the full scientific answer, not just the letter. Do not put A/B/C/D in place of the option text. answer_value must be A/B/C/D, and answer must exactly match the full text of the correct option. Make distractors scientifically plausible and mutually exclusive. For short_answer, options must be an empty array, answer_value must be an empty string, answer must be a concise model answer, and marking_criteria must be an array of explicit mark points. Do not include markdown or commentary."
  ].join("\n\n");
  const ai=await env.AI.run("@cf/meta/llama-3.3-70b-instruct-fp8-fast",{messages:[{role:"system",content:"Write rigorous, original IGCSE Biology and IB Chemistry examination papers. Return valid JSON only. Keep marking keys out of student prompts."},{role:"user",content:prompt}],temperature:0.15,max_tokens:7800});
  const parsed=extractJSON(ai);if(!Array.isArray(parsed.questions)||parsed.questions.length!==count)throw new Error("The AI could not generate the complete requested paper. Please try a smaller paper.");
  const questions=parsed.questions.map(cleanQuestion);
  const created=await db(env,"/rest/v1/exam_attempts?select=id,started_at",{method:"POST",headers:{Prefer:"return=representation"},body:JSON.stringify({student_id:user.id,grade,exam_style:style,subject,title:style+" "+(grade===9?"Biology":"Chemistry")+" — AI Practice Paper",question_count:count,duration_seconds:duration,selected_topics:topics,difficulty,generation_source:"ai",status:"in_progress"})});
  if(!created?.length)throw new Error("The examination attempt could not be saved.");attemptId=created[0].id;
  const rows=questions.map(q=>({exam_attempt_id:attemptId,question_id:null,position:q.position,marks:q.marks,question_snapshot:{prompt:q.prompt,question_type:q.type,topic:q.topic,question_style:q.question_style,options:q.options,table:q.table,visuals:q.visuals,marks:q.marks}}));
  const saved=await db(env,"/rest/v1/exam_attempt_questions?select=id,position,marks,question_snapshot",{method:"POST",headers:{Prefer:"return=representation"},body:JSON.stringify(rows)});
  if(!Array.isArray(saved)||saved.length!==count)throw new Error("The generated questions could not be saved completely.");
  const keys=saved.map(row=>{const q=questions[row.position-1];return {exam_attempt_question_id:row.id,answer_key:{answer:q.answer,answer_value:q.answer_value,accepted_answers:q.accepted_answers,marking_criteria:q.marking_criteria,explanation:q.explanation}};});
  await db(env,"/rest/v1/generated_exam_question_keys",{method:"POST",body:JSON.stringify(keys)});
  saved.sort((a,b)=>a.position-b.position);
  return json({success:true,generation_source:"ai",attempt_id:attemptId,exam_style:style,subject,grade,question_count:count,duration_seconds:duration,started_at:created[0].started_at,questions:saved.map(row=>({id:row.id,position:row.position,marks:row.marks,prompt:row.question_snapshot.prompt,question_type:row.question_snapshot.question_type,topic:row.question_snapshot.topic,question_style:row.question_snapshot.question_style,options:row.question_snapshot.options,table:row.question_snapshot.table||null,visuals:row.question_snapshot.visuals||[]}))});
 }catch(error){
  if(attemptId&&env.SUPABASE_URL&&env.SUPABASE_SERVICE_ROLE_KEY){try{await db(env,"/rest/v1/exam_attempts?id=eq."+encodeURIComponent(attemptId),{method:"DELETE"});}catch{}}
  console.error("AI examination generation error:",error);return json({success:false,error:error.message||"AI examination generation failed."},400);
 }
}