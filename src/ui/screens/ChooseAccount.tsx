import { useState } from 'react';
import * as sync from '../../sync/runner';
import { useSyncStatus, type AccountType } from '../../sync/status';
import { Button } from '../components/ui';
import { showToast } from '../toast';

const OPTIONS: { type: AccountType; title: string; body: string }[] = [
  { type: 'individual', title: 'for myself', body: 'build your own programs, or follow one a trainer makes for you.' },
  { type: 'trainer', title: "i'm a trainer", body: 'build programs for clients and see what they log. you can train yourself too.' },
];

/** Shown once, right after an account's first sign-in. */
export default function ChooseAccount() {
  const [busy, setBusy] = useState(false);
  // Someone who hid their email from Apple's page gets a new account, even if they have one already.
  const newApple = useSyncStatus().apple === 'only';
  const act = async (p: () => Promise<unknown>) => {
    setBusy(true);
    try {
      await p();
    } catch (e) {
      showToast(e instanceof Error ? e.message : String(e));
    } finally {
      setBusy(false);
    }
  };
  return (
    <main className="pt-safe mx-auto flex min-h-dvh max-w-md flex-col justify-center gap-4 p-6">
      <h1 className="text-3xl font-bold">how will you use workout guy?</h1>
      <p className="text-dim">you pick this once.</p>
      {newApple && (
        <section aria-label="new account" className="flex flex-col gap-3 rounded-2xl border border-line p-5">
          <span>
            <span className="block text-lg font-bold">this is a new account</span>
            <span className="text-dim">used workout guy before? your programs are in the account you made with your email or Google. go back and sign in that way.</span>
          </span>
          <Button disabled={busy} onClick={() => void act(sync.signOut)}>
            use my other account
          </Button>
        </section>
      )}
      {OPTIONS.map((o) => (
        <button
          key={o.type}
          type="button"
          disabled={busy}
          onClick={() => void act(() => sync.chooseAccountType(o.type))}
          className="rounded-2xl border border-line bg-panel p-5 text-left active:bg-raised disabled:opacity-60"
        >
          <span className="block text-xl font-bold">{o.title}</span>
          <span className="text-dim">{o.body}</span>
        </button>
      ))}
    </main>
  );
}
