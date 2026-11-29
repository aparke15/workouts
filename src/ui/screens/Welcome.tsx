import { useState } from 'react';
import * as sync from '../../sync/runner';
import { Turnstile, captchaSiteKey } from '../components/Turnstile';
import { Button, Field, inputCls } from '../components/ui';
import { showToast } from '../toast';

/** The whole app when signed out (builds with sync). Signing in and signing up are the same step. */
export default function Welcome() {
  const [email, setEmail] = useState('');
  const [code, setCode] = useState('');
  const [sent, setSent] = useState(false);
  const [busy, setBusy] = useState(false);
  const siteKey = captchaSiteKey();
  const [token, setToken] = useState<string | undefined>();
  const [used, setUsed] = useState(0);
  const needsCaptcha = siteKey !== undefined && !token;
  // Each token works once: take it and ask the widget for a new one.
  const takeToken = () => {
    const t = token;
    if (siteKey) setUsed((n) => n + 1);
    return t;
  };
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
  return (
    <main className="pt-safe mx-auto flex min-h-dvh max-w-md flex-col justify-center gap-4 p-6">
      <h1 className="text-4xl font-bold">workout guy</h1>
      <p className="text-dim">sign in or create an account. we email you a code; there's no password.</p>
      <Field label="email">
        <input className={inputCls} type="email" inputMode="email" autoComplete="email" value={email} onChange={(e) => setEmail(e.target.value)} disabled={sent} />
      </Field>
      {!sent ? (
        <Button variant="primary" size="lg" disabled={busy || needsCaptcha || !/\S+@\S+\.\S+/.test(email)} onClick={() => void go(sync.sendCode(email, takeToken())).then((ok) => setSent(ok))}>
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
      {siteKey && <Turnstile siteKey={siteKey} resetKey={used} onToken={setToken} />}
    </main>
  );
}
