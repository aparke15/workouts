import { useEffect, useRef, useState } from 'react';

/*
 * Google's own "Sign in with Google" button (Google Identity Services). Google signs the person
 * in to this site, so its screen names this site rather than the Supabase project, and hands
 * back an ID token that Supabase checks (signInWithIdToken).
 *
 * Replay protection: each attempt makes a random nonce. Google bakes its SHA-256 into the token;
 * Supabase gets the raw value and checks they match, so a token lifted from elsewhere is useless.
 *
 * Only used when the build has VITE_GOOGLE_CLIENT_ID. If Google's script can't load, `onUnavailable`
 * fires so the page can offer the redirect sign-in instead.
 */

interface CredentialResponse {
  credential: string;
}

interface GoogleId {
  initialize(cfg: {
    client_id: string;
    nonce: string;
    callback: (r: CredentialResponse) => void;
    auto_select?: boolean;
    cancel_on_tap_outside?: boolean;
    itp_support?: boolean;
  }): void;
  renderButton(el: HTMLElement, opts: { theme?: string; size?: string; text?: string; shape?: string; width?: number; logo_alignment?: string }): void;
  disableAutoSelect(): void;
}

declare global {
  interface Window {
    google?: { accounts?: { id?: GoogleId } };
  }
}

const SCRIPT = 'https://accounts.google.com/gsi/client';
// Hugs "Continue with Google" so the side padding roughly matches the top and bottom. Google grows
// the button for longer translations (its min-width is the content), so nothing gets cut off.
const BUTTON_WIDTH = 220;
let loading: Promise<GoogleId> | undefined;

function load(): Promise<GoogleId> {
  loading ??= new Promise((resolve, reject) => {
    const s = document.createElement('script');
    s.src = SCRIPT;
    s.async = true;
    s.onload = () => {
      const id = window.google?.accounts?.id;
      if (id) resolve(id);
      else reject(new Error('google sign-in failed to load'));
    };
    s.onerror = () => {
      loading = undefined;
      reject(new Error("couldn't reach google sign-in"));
    };
    document.head.appendChild(s);
  });
  return loading;
}

export const googleClientId = (): string | undefined => import.meta.env.VITE_GOOGLE_CLIENT_ID?.trim() || undefined;

/** A random nonce and its SHA-256 (hex), the form Google puts in the token. */
export async function makeNonce(): Promise<{ raw: string; hashed: string }> {
  const bytes = crypto.getRandomValues(new Uint8Array(32));
  const raw = Array.from(bytes, (b) => b.toString(16).padStart(2, '0')).join('');
  const digest = new Uint8Array(await crypto.subtle.digest('SHA-256', new TextEncoder().encode(raw)));
  return { raw, hashed: Array.from(digest, (b) => b.toString(16).padStart(2, '0')).join('') };
}

export function GoogleButton({
  clientId,
  onCredential,
  onUnavailable,
}: {
  clientId: string;
  onCredential: (idToken: string, rawNonce: string) => void;
  onUnavailable: () => void;
}) {
  const el = useRef<HTMLDivElement>(null);
  const [ready, setReady] = useState(false);
  const handlers = useRef({ onCredential, onUnavailable });
  handlers.current = { onCredential, onUnavailable };

  useEffect(() => {
    let gone = false;
    void (async () => {
      try {
        const [id, nonce] = await Promise.all([load(), makeNonce()]);
        if (gone || !el.current) return;
        id.initialize({
          client_id: clientId,
          nonce: nonce.hashed,
          callback: (r) => handlers.current.onCredential(r.credential, nonce.raw),
          auto_select: false,
          cancel_on_tap_outside: true,
          itp_support: true,
        });
        id.renderButton(el.current, {
          theme: 'filled_black',
          size: 'large',
          text: 'continue_with',
          shape: 'pill',
          logo_alignment: 'center',
          width: BUTTON_WIDTH,
        });
        setReady(true);
      } catch {
        if (!gone) handlers.current.onUnavailable();
      }
    })();
    return () => {
      gone = true;
    };
  }, [clientId]);

  // Google draws into `el`; React never puts anything in it.
  return (
    <div className="flex min-h-11 flex-col items-center justify-center">
      <div ref={el} className="flex w-full justify-center" />
      {!ready && <span className="text-sm text-dim">loading google sign-in…</span>}
    </div>
  );
}
