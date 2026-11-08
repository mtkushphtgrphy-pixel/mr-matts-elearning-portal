// Load the Supabase client with a secondary CDN fallback. If the primary
// CDN is unavailable in a student's network, the portal can still start.
let createClient;
try {
  ({ createClient } = await import("https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2/+esm"));
} catch (primaryCdnError) {
  console.warn("Primary Supabase CDN failed; trying the fallback CDN.", primaryCdnError);
  ({ createClient } = await import("https://esm.sh/@supabase/supabase-js@2"));
}

const SUPABASE_URL = "https://zlsqqzipbiklhrilatyh.supabase.co";

const SUPABASE_PUBLISHABLE_KEY =
  "sb_publishable_tZLag8SwzRZLrVFPj3x1Kg_1utqeQQO";

export const supabase = createClient(
  SUPABASE_URL,
  SUPABASE_PUBLISHABLE_KEY
);
