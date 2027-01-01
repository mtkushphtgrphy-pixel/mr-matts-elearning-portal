# Mr. Matt's eLearning Portal

## Cloudflare Workers deployment

This repository is configured as a Cloudflare Worker with static assets. The Worker entry point is `worker.js`; the existing HTML, CSS, JavaScript, and asset folders are served through the `ASSETS` binding. Existing Pages-style API handlers in `functions/api/` are dispatched by the Worker so the current `/api/*` endpoints continue to work on a `workers.dev` hostname.

### One-time setup

1. In the Cloudflare account that should own this deployment, make sure Workers & Pages is enabled and the account has a Workers subdomain.
2. From a terminal in the repository root, authenticate Wrangler:

   ```bash
   npx wrangler login
   ```

3. Add the server-side values as Worker secrets. Run each command and paste the matching value when prompted:

   ```bash
   npx wrangler secret put SUPABASE_URL
   npx wrangler secret put SUPABASE_ANON_KEY
   npx wrangler secret put SUPABASE_SERVICE_ROLE_KEY
   npx wrangler secret put BRAVE_SEARCH_API_KEY
   ```

   `SUPABASE_PUBLISHABLE_KEY` is optional for server handlers that support it; the browser client key is already configured in `supabase.js`. Never commit a Supabase service-role key or a Brave API key to this repository.

4. Deploy:

   ```bash
   npx wrangler deploy
   ```

Wrangler will report the deployed `workers.dev` URL. The exact hostname depends on the Cloudflare account's Workers subdomain. The Worker AI binding is declared in `wrangler.jsonc`; enable Workers AI for the account if it is not already available.

### API routing

The Worker routes all 19 existing POST endpoints under `/api/` to their matching Pages Function module. Static requests are served from the repository's existing root assets. Server-side source folders and the Worker configuration are blocked from public asset serving.

### Notes

- Keep the Supabase project and its existing database policies unchanged during this hosting migration.
- This migration changes the hosting runtime and deployment configuration; it does not migrate or modify student data.
- After deployment, test sign-in, student and teacher dashboards, AI quiz/exam tools, and assignment workflows. Confirm the Worker secrets and Workers AI binding if any API returns a configuration error.
