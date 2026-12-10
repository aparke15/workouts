import { useEffect, useState } from 'react';
import { EQUIPMENT, LIBRARY_LIMITS, isValidLibraryName, parseSharedEntry, type Equipment, type Muscle } from '../../domain/library';
import type { Metric } from '../../domain/types';
import * as sync from '../../sync/runner';
import { Chips, MusclePicker } from '../components/LibraryPicker';
import { BottomSheet, Button, Segmented, inputCls } from '../components/ui';
import { showToast } from '../toast';

/*
 * For library admins only (the server decides who; see library_admins in schema.sql): the
 * queue of suggested exercises. Fix a name, metric, muscles or equipment, then approve, or reject.
 */

interface Pending {
  id: string;
  name: string;
  metric: Metric;
  muscles: Muscle[];
  mains?: number;
  equipment: Equipment[];
  suggestedBy: number;
}

function parsePending(raw: unknown): Pending | undefined {
  const r = raw as Record<string, unknown> | null;
  // Same checks as any shared entry, but a suggestion's name may still need fixing: keep it as text.
  const e = parseSharedEntry({ ...r, status: 'pending', name: 'placeholder' });
  if (!e || typeof r?.['name'] !== 'string') return undefined;
  return { id: e.id, name: r['name'].slice(0, 200), metric: e.metric, muscles: e.muscles, mains: e.mains, equipment: e.equipment, suggestedBy: Number(r['suggested_by']) || 1 };
}

export function LibraryAdmin() {
  const [admin, setAdmin] = useState(false);
  const [queue, setQueue] = useState<Pending[] | null>(null);
  const [open, setOpen] = useState(false);
  const load = () =>
    sync
      .libraryPending()
      .then((rows) => setQueue((rows ?? []).map(parsePending).filter((x): x is Pending => x !== undefined)))
      .catch((e: unknown) => showToast(e instanceof Error ? e.message : String(e)));

  useEffect(() => {
    let gone = false;
    sync
      .libraryIsAdmin()
      .then((a) => {
        if (gone || !a) return;
        setAdmin(true);
        void load();
      })
      .catch(() => undefined);
    return () => {
      gone = true;
    };
  }, []);

  if (!admin) return null;
  return (
    <section className="flex flex-col gap-2">
      <div className="text-sm font-semibold uppercase tracking-wide text-dim">exercise library</div>
      <Button onClick={() => setOpen(true)}>{queue === null ? 'review suggestions' : `review suggestions (${queue.length} waiting)`}</Button>
      <BottomSheet open={open} onClose={() => setOpen(false)} title="suggested exercises">
        {queue?.length === 0 && <p className="text-dim">nothing waiting for review.</p>}
        {queue?.map((p) => (
          <ReviewItem key={p.id} item={p} onDone={() => setQueue((q) => q?.filter((x) => x.id !== p.id) ?? null)} />
        ))}
      </BottomSheet>
    </section>
  );
}

function ReviewItem({ item, onDone }: { item: Pending; onDone: () => void }) {
  const [v, setV] = useState(item);
  const [busy, setBusy] = useState(false);
  const decide = async (approve: boolean) => {
    setBusy(true);
    try {
      await sync.libraryReview(item.id, approve, approve ? { name: v.name, metric: v.metric, muscles: v.muscles, mains: v.mains, equipment: v.equipment } : {});
      showToast(approve ? `“${v.name}” added to the library` : `“${item.name}” rejected`);
      onDone();
    } catch (e) {
      showToast(e instanceof Error ? e.message : String(e));
      setBusy(false);
    }
  };
  return (
    <article aria-label={`suggestion ${item.name}`} className="flex flex-col gap-3 rounded-2xl border border-line p-3">
      <div className="flex items-baseline justify-between gap-2">
        <input
          className={`${inputCls} min-w-0 flex-1`}
          aria-label="exercise name"
          value={v.name}
          maxLength={LIBRARY_LIMITS.name}
          onChange={(e) => setV({ ...v, name: e.target.value })}
        />
      </div>
      <span className="text-sm text-dim">
        suggested by {item.suggestedBy} account{item.suggestedBy === 1 ? '' : 's'}
      </span>
      <Segmented<Metric>
        label="metric"
        value={v.metric}
        onChange={(metric) => setV({ ...v, metric })}
        options={[
          { value: 'weight_reps', label: 'weight × reps' },
          { value: 'reps_only', label: 'reps' },
          { value: 'time', label: 'time' },
        ]}
      />
      <div className="flex flex-col gap-1.5">
        <MusclePicker value={v} onChange={(muscles) => setV({ ...v, ...muscles })} />
      </div>
      <Chips label="equipment" options={EQUIPMENT} value={v.equipment} max={LIBRARY_LIMITS.equipment} onChange={(equipment) => setV({ ...v, equipment })} />
      <div className="grid grid-cols-2 gap-2">
        <Button variant="danger" disabled={busy} onClick={() => void decide(false)}>
          reject
        </Button>
        <Button variant="hit" disabled={busy || !isValidLibraryName(v.name)} onClick={() => void decide(true)}>
          approve
        </Button>
      </div>
    </article>
  );
}
