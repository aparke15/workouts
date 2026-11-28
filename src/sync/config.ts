/** True when this build has a Supabase project configured. Cheap: no Supabase code is loaded. */
export const syncConfigured = (): boolean => Boolean(import.meta.env.VITE_SUPABASE_URL?.trim() && import.meta.env.VITE_SUPABASE_ANON_KEY?.trim());
