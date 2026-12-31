interface ImportMetaEnv {
  /** Supabase project URL. Unset = local-only (sync screen explains how to turn it on). */
  readonly VITE_SUPABASE_URL?: string;
  /** Supabase anon (publishable) key. Safe to ship: access is enforced by row-level security. */
  readonly VITE_SUPABASE_ANON_KEY?: string;
  /** Google OAuth web client ID. Set: Google's own button (its screen names this site). Unset: the redirect below. */
  readonly VITE_GOOGLE_CLIENT_ID?: string;
  /** "true" shows "continue with Google". Turn the Google provider on in Supabase first. */
  readonly VITE_GOOGLE_SIGN_IN?: string;
  /** "true" shows "Continue with Apple". Set the Apple provider up in Supabase first (ios/docs/apple-sign-in.md). */
  readonly VITE_APPLE_SIGN_IN?: string;
  /** Contact address shown on the privacy policy (read at build time only). */
  readonly VITE_CONTACT_EMAIL?: string;
  /** Cloudflare Turnstile site key. Set it once CAPTCHA is on in Supabase (Authentication → Attack Protection). */
  readonly VITE_TURNSTILE_SITE_KEY?: string;
}

