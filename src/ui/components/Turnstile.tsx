import { useEffect, useRef } from 'react';

/*
 * Cloudflare Turnstile, the CAPTCHA Supabase checks before it sends a sign-in code (so nobody
 * can script the sign-in form into an email cannon). Only rendered when the build has
 * VITE_TURNSTILE_SITE_KEY; Supabase's CAPTCHA setting must use the matching secret.
 */

interface TurnstileApi {
  render(
    el: HTMLElement,
    opts: { sitekey: string; theme?: 'dark' | 'light' | 'auto'; callback: (token: string) => void; 'expired-callback': () => void; 'error-callback': () => void },
  ): string;
  reset(id: string): void;
  remove(id: string): void;
}

declare global {
  interface Window {
    turnstile?: TurnstileApi;
  }
}

const SCRIPT = 'https://challenges.cloudflare.com/turnstile/v0/api.js?render=explicit';
let loading: Promise<TurnstileApi> | undefined;

function load(): Promise<TurnstileApi> {
  loading ??= new Promise((resolve, reject) => {
    const s = document.createElement('script');
    s.src = SCRIPT;
    s.async = true;
    s.onload = () => (window.turnstile ? resolve(window.turnstile) : reject(new Error('captcha failed to load')));
    s.onerror = () => {
      loading = undefined;
      reject(new Error("couldn't load the captcha. check your connection."));
    };
    document.head.appendChild(s);
  });
  return loading;
}

export const captchaSiteKey = (): string | undefined => import.meta.env.VITE_TURNSTILE_SITE_KEY?.trim() || undefined;

/** Calls `onToken` with a fresh token (or undefined when it expires). Bump `resetKey` after using a token: each works once. */
export function Turnstile({ siteKey, resetKey, onToken }: { siteKey: string; resetKey: number; onToken: (token: string | undefined) => void }) {
  const el = useRef<HTMLDivElement>(null);
  const widget = useRef<{ api: TurnstileApi; id: string } | undefined>(undefined);
  const cb = useRef(onToken);
  cb.current = onToken;

  useEffect(() => {
    let gone = false;
    void load()
      .then((api) => {
        if (gone || !el.current) return;
        const id = api.render(el.current, {
          sitekey: siteKey,
          theme: 'dark',
          callback: (t) => cb.current(t),
          'expired-callback': () => cb.current(undefined),
          'error-callback': () => cb.current(undefined),
        });
        widget.current = { api, id };
      })
      .catch(() => cb.current(undefined));
    return () => {
      gone = true;
      if (widget.current) widget.current.api.remove(widget.current.id);
      widget.current = undefined;
    };
  }, [siteKey]);

  useEffect(() => {
    if (resetKey === 0 || !widget.current) return;
    cb.current(undefined);
    widget.current.api.reset(widget.current.id);
  }, [resetKey]);

  return <div ref={el} className="min-h-[65px]" />;
}
