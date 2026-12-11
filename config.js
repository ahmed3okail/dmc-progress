// Injaz production config (branch v2 = the Injaz app at injaz.blueprintegypt.com).
// The old DMC tracker lives on branch main with its own config.js and database — never merge v2 into main.
// The publishable key is safe to publish — the database is protected by Row Level Security.
// NEVER put a secret (sb_secret_...) or service_role key here.
window.DMC_CONFIG = {
  SUPABASE_URL: "https://kgqashsqpmacwxyolfjs.supabase.co",
  SUPABASE_ANON_KEY: "sb_publishable_M-qJWUU3Ny9HPe4d0iBmfA_nUvLn1sC",
  ENV: "prod"
};
