import { useState } from 'react';
import * as sync from '../../sync/runner';
import type { AccountType } from '../../sync/status';
import { showToast } from '../toast';

const OPTIONS: { type: AccountType; title: string; body: string }[] = [
  { type: 'individual', title: 'for myself', body: 'build your own programs, or follow one a trainer makes for you.' },
  { type: 'trainer', title: "i'm a trainer", body: 'build programs for clients and see what they log. you can train yourself too.' },
];

/** Shown once, right after an account's first sign-in. */
export default function ChooseAccount() {
  const [busy, setBusy] = useState(false);
  const choose = async (type: AccountType) => {
    setBusy(true);
    try {
      await sync.chooseAccountType(type);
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
      {OPTIONS.map((o) => (
        <button
          key={o.type}
          type="button"
          disabled={busy}
          onClick={() => void choose(o.type)}
          className="rounded-2xl border border-line bg-panel p-5 text-left active:bg-raised disabled:opacity-60"
        >
          <span className="block text-xl font-bold">{o.title}</span>
          <span className="text-dim">{o.body}</span>
        </button>
      ))}
    </main>
  );
}
