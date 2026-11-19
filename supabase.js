let createClient;
try { ({ createClient } = await import("https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2/+esm")); }
catch (primaryCdnError) { console.warn("Primary Supabase CDN failed; trying the fallback CDN.",primaryCdnError);({ createClient } = await import("https://esm.sh/@supabase/supabase-js@2")); }
const SUPABASE_URL="https://psdwsudtcvdnxyxgremw.supabase.co";
const SUPABASE_PUBLISHABLE_KEY="eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6InBzZHdzdWR0Y3Zkbnh5eGdyZW13Iiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTUwNzU5MTgsImV4cCI6MjExMDY1MTkxOH0.DulsmtkPBLLW52v6yUNAoWQ_Maz-8YK8NEh49EiniCU";
const REMEMBER_SESSION_KEY="mrmatts-remember-session";
function authStorageTarget(){try{return localStorage.getItem(REMEMBER_SESSION_KEY)==="false"?sessionStorage:localStorage;}catch(_){return sessionStorage;}}
const authStorage={getItem(key){return authStorageTarget().getItem(key);},setItem(key,value){authStorageTarget().setItem(key,value);},removeItem(key){authStorageTarget().removeItem(key);}};
export const supabase=createClient(SUPABASE_URL,SUPABASE_PUBLISHABLE_KEY,{auth:{storage:authStorage,persistSession:true,autoRefreshToken:true,detectSessionInUrl:true}});
