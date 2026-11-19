let createClient;
try { ({ createClient } = await import("https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2/+esm")); }
catch (primaryCdnError) { console.warn("Primary Supabase CDN failed; trying the fallback CDN.",primaryCdnError);({ createClient } = await import("https://esm.sh/@supabase/supabase-js@2")); }
const SUPABASE_URL="https://zlsqqzipbiklhrilatyh.supabase.co";
const SUPABASE_PUBLISHABLE_KEY="sb_publishable_tZLag8SwzRZLrVFPj3x1Kg_1utqeQQO";
const REMEMBER_SESSION_KEY="mrmatts-remember-session";
function authStorageTarget(){try{return localStorage.getItem(REMEMBER_SESSION_KEY)==="false"?sessionStorage:localStorage;}catch(_){return sessionStorage;}}
const authStorage={getItem(key){return authStorageTarget().getItem(key);},setItem(key,value){authStorageTarget().setItem(key,value);},removeItem(key){authStorageTarget().removeItem(key);}};
export const supabase=createClient(SUPABASE_URL,SUPABASE_PUBLISHABLE_KEY,{auth:{storage:authStorage,persistSession:true,autoRefreshToken:true,detectSessionInUrl:true}});
