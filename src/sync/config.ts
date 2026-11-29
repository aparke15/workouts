/** True when this build has a Supabase project configured. Cheap: no Supabase code is loaded. */
/** True when Google sign-in is turned on for this build (it must be on in Supabase too). */
export const googleSignIn = (): boolean => import.meta.env.VITE_GOOGLE_SIGN_IN?.trim() === 'true';

export const syncConfigured = (): boolean => Boolean(import.meta.env.VITE_SUPABASE_URL?.trim() && import.meta.env.VITE_SUPABASE_ANON_KEY?.trim());
