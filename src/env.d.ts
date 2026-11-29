interface ImportMetaEnv {
  /** Supabase project URL. Unset = local-only (sync screen explains how to turn it on). */
  readonly VITE_SUPABASE_URL?: string;
  /** Supabase anon (publishable) key. Safe to ship: access is enforced by row-level security. */
  readonly VITE_SUPABASE_ANON_KEY?: string;
  /** Cloudflare Turnstile site key. Set it once CAPTCHA is on in Supabase (Authentication → Attack Protection). */
  readonly VITE_TURNSTILE_SITE_KEY?: string;
}

