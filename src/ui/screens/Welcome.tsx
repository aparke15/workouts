import { useEffect, useState } from 'react';
import { appleSignIn, googleSignIn } from '../../sync/config';
import * as sync from '../../sync/runner';
import { ACCOUNT_BLOCKED } from '../../sync/supabase';
import { GoogleButton, googleClientId } from '../components/GoogleButton';
import { Turnstile, captchaSiteKey } from '../components/Turnstile';
import { Button, Field, inputCls } from '../components/ui';
import { showToast } from '../toast';
import appleLogo from '../apple-logo.png';

/** Which provider's page this tab left for, to name it ("Apple ") if the person comes back without signing in. */
const LEFT_FOR = 'signIn.leftFor';

function leftFor(provider?: 'Apple' | 'google'): string {
  try {
    const last = sessionStorage.getItem(LEFT_FOR);
    if (provider) sessionStorage.setItem(LEFT_FOR, provider);
    else sessionStorage.removeItem(LEFT_FOR);
    if (last) return `${last} `;
  } catch {
    // No storage: only the wording is at stake.
  }
  return appleSignIn() ? '' : 'google ';
}

/** The whole app when signed out (builds with sync). Signing in and signing up are the same step. */
export default function Welcome() {
  const [email, setEmail] = useState('');
  const [code, setCode] = useState('');
  const [sent, setSent] = useState(false);
  const [busy, setBusy] = useState(false);
  const siteKey = captchaSiteKey();
  const clientId = googleClientId();
  const redirect = googleSignIn();
  const apple = appleSignIn();
  // Google's button when it's set up and its script loads; the redirect otherwise.
  const [buttonFailed, setButtonFailed] = useState(false);
  const useButton = clientId !== undefined && !buttonFailed;
  const [token, setToken] = useState<string | undefined>();
  const [used, setUsed] = useState(0);
  const needsCaptcha = siteKey !== undefined && !token;
  // Each token works once: take it and ask the widget for a new one.
  const takeToken = () => {
    const t = token;
    if (siteKey) setUsed((n) => n + 1);
    return t;
  };
  // Coming back from Google or Apple with an error (e.g. they cancelled): say so, and tidy the address.
  useEffect(() => {
    const q = new URLSearchParams(location.search);
    // Supabase sends an empty description when the provider gave none, as for a cancel.
    const err = q.get('error_description') || q.get('error');
    if (!err) return;
    const provider = leftFor();
    if (q.get('error_code') === 'user_banned') showToast(ACCOUNT_BLOCKED);
    else showToast(/denied|cancel/i.test(err) ? `${provider}sign-in was cancelled` : `${provider}sign-in failed: ${err}`);
    // Supabase repeats the error after the #, so that goes too.
    history.replaceState(null, '', location.pathname);
  }, []);
  const go = async (p: Promise<unknown>) => {
    setBusy(true);
    try {
      await p;
      return true;
    } catch (e) {
      showToast(e instanceof Error ? e.message : String(e));
      return false;
    } finally {
      setBusy(false);
    }
  };
  const toGoogle = () => {
    leftFor('google');
    void go(sync.signInWithGoogle());
  };
  return (
    <main className="pt-safe mx-auto flex min-h-dvh max-w-md flex-col justify-center gap-4 p-6">
      <h1 className="text-4xl font-bold">workout guy</h1>
      <p className="text-dim">sign in or create an account. there's no password.</p>
      {(apple || useButton || redirect) && !sent && (
        <>
          {apple && (
            <button
              type="button"
              disabled={busy}
              onClick={() => {
                leftFor('Apple');
                void go(sync.signInWithApple());
              }}
              className="flex h-14 items-center justify-center gap-1 rounded-xl border border-line bg-white px-4 text-xl font-semibold text-black active:bg-neutral-200 disabled:opacity-40"
            >
              {/* Apple's own artwork, from its button service. Its height is the button's; the sides are padding. */}
              <img src={appleLogo} alt="" className="h-14 w-7 object-cover mix-blend-multiply" />
              Continue with Apple
            </button>
          )}
          {useButton && clientId && (
            <GoogleButton clientId={clientId} onCredential={(t, nonce) => void go(sync.signInWithGoogleToken(t, nonce))} onUnavailable={() => setButtonFailed(true)} />
          )}
          {useButton && redirect && (
            <button type="button" disabled={busy} onClick={toGoogle} className="-mt-2 text-sm text-dim underline underline-offset-2">
              google button not working? use google's sign-in page
            </button>
          )}
          {!useButton && redirect && (
            <button
              type="button"
              disabled={busy}
              onClick={toGoogle}
              className="flex h-14 items-center justify-center gap-3 rounded-xl bg-white px-4 text-lg font-semibold text-[#1f1f1f] active:bg-neutral-200 disabled:opacity-40"
            >
              <GoogleLogo />
              continue with Google
            </button>
          )}
          {apple && (
            <p className="text-sm text-dim">already have an account? sign in the way you did before. hiding your email from us with Apple starts a new account.</p>
          )}
          <div className="flex items-center gap-3 text-sm text-dim">
            <span className="h-px flex-1 bg-line" />
            or get a code by email
            <span className="h-px flex-1 bg-line" />
          </div>
        </>
      )}
      <Field label="email">
        <input className={inputCls} type="email" inputMode="email" autoComplete="email" value={email} onChange={(e) => setEmail(e.target.value)} disabled={sent} />
      </Field>
      {!sent ? (
        <Button
          variant="primary"
          size="lg"
          disabled={busy || needsCaptcha || !/\S+@\S+\.\S+/.test(email)}
          onClick={() => void go(sync.sendCode(email, takeToken())).then((ok) => setSent(ok))}
        >
          email me a code
        </Button>
      ) : (
        <>
          <p className="text-sm text-dim">check {email.trim()} (and the spam folder) for a code.</p>
          <Field label="code from the email">
            <input
              className={`${inputCls} text-center text-2xl tracking-[0.3em]`}
              inputMode="numeric"
              autoComplete="one-time-code"
              autoFocus
              value={code}
              onChange={(e) => setCode(e.target.value.replace(/\D/g, '').slice(0, 10))}
            />
          </Field>
          <Button variant="primary" size="lg" disabled={busy || needsCaptcha || code.length < 6} onClick={() => void go(sync.verifyCode(email, code, takeToken()))}>
            sign in
          </Button>
          <Button variant="ghost" onClick={() => (setSent(false), setCode(''))}>
            use a different email
          </Button>
        </>
      )}
      <p className="text-center text-sm text-dim">
        <a className="underline underline-offset-2" href="/privacy.html">
          privacy policy
        </a>
        {' · '}
        <a className="underline underline-offset-2" href="/support.html">
          support
        </a>
      </p>
      {siteKey && <Turnstile siteKey={siteKey} resetKey={used} onToken={setToken} />}
    </main>
  );
}

/** Google's "G", as its sign-in branding asks for. */
function GoogleLogo() {
  return (
    <svg viewBox="0 0 48 48" className="h-6 w-6" aria-hidden>
      <path fill="#EA4335" d="M24 9.5c3.54 0 6.71 1.22 9.21 3.6l6.85-6.85C35.9 2.38 30.47 0 24 0 14.62 0 6.51 5.38 2.56 13.22l7.98 6.19C12.43 13.72 17.74 9.5 24 9.5z" />
      <path fill="#4285F4" d="M46.98 24.55c0-1.57-.15-3.09-.38-4.55H24v9.02h12.94c-.58 2.96-2.26 5.48-4.78 7.18l7.73 6c4.51-4.18 7.09-10.36 7.09-17.65z" />
      <path fill="#FBBC05" d="M10.53 28.59c-.48-1.45-.76-2.99-.76-4.59s.27-3.14.76-4.59l-7.98-6.19C.92 16.46 0 20.12 0 24c0 3.88.92 7.54 2.56 10.78l7.97-6.19z" />
      <path fill="#34A853" d="M24 48c6.48 0 11.93-2.13 15.89-5.81l-7.73-6c-2.15 1.45-4.92 2.3-8.16 2.3-6.26 0-11.57-4.22-13.47-9.91l-7.98 6.19C6.51 42.62 14.62 48 24 48z" />
    </svg>
  );
}
