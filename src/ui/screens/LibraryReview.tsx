import { useEffect, useState } from 'react';
import { howToToDraft, parseHowToDraft, type HowToDraft } from '../../domain/howto';
import { EQUIPMENT, LIBRARY_LIMITS, isValidLibraryName, parseSuggestion, type Suggestion } from '../../domain/library';
import type { LibraryMetric } from '../../domain/types';
import * as sync from '../../sync/runner';
import { Chips, MusclePicker } from '../components/LibraryPicker';
import { BottomSheet, Button, Segmented, inputCls } from '../components/ui';
import { HowToFields } from '../howto';
import { showToast } from '../toast';

/*
 * For library admins only (the server decides who; see library_admins in schema.sql): the
 * queue of suggested exercises. Fix a name, metric, muscles or equipment, then approve, or reject.
 */

export function LibraryAdmin() {
  const [admin, setAdmin] = useState(false);
  const [queue, setQueue] = useState<Suggestion[] | null>(null);
  const [open, setOpen] = useState(false);
  const load = () =>
    sync
      .libraryPending()
      .then((rows) => setQueue((rows ?? []).map(parseSuggestion).filter((x): x is Suggestion => x !== undefined)))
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

function ReviewItem({ item, onDone }: { item: Suggestion; onDone: () => void }) {
  const [v, setV] = useState(item);
  const [draft, setDraft] = useState<HowToDraft>(() => howToToDraft(item.howto));
  const [showHowTo, setShowHowTo] = useState(() => Boolean(item.howto));
  const [busy, setBusy] = useState(false);
  const parsed = parseHowToDraft(draft);
  const decide = async (approve: boolean, dropHowTo = false) => {
    setBusy(true);
    try {
      const fix = approve
        ? {
            name: v.name,
            metric: v.metric,
            muscles: v.muscles,
            mains: v.mains,
            equipment: v.equipment,
            ...(dropHowTo || !parsed.howto ? { dropHowTo: true } : { howto: parsed.howto }),
          }
        : {};
      await sync.libraryReview(item.id, approve, fix);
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
      <Segmented<LibraryMetric>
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
      {showHowTo ? (
        <div className="flex flex-col gap-2 rounded-xl border border-line p-2.5">
          <div className="flex items-baseline justify-between gap-2">
            <span className="text-sm font-semibold uppercase tracking-wide text-dim">suggested how-to</span>
            {item.howto && (
              <Button variant="ghost" size="sm" disabled={busy || !isValidLibraryName(v.name)} onClick={() => void decide(true, true)}>
                remove how-to
              </Button>
            )}
          </div>
          <HowToFields value={draft} onChange={setDraft} />
        </div>
      ) : (
        <Button variant="ghost" size="sm" className="self-start" onClick={() => setShowHowTo(true)}>
          + add how-to
        </Button>
      )}
      <div className="grid grid-cols-2 gap-2">
        <Button variant="danger" disabled={busy} onClick={() => void decide(false)}>
          reject
        </Button>
        <Button variant="hit" disabled={busy || !isValidLibraryName(v.name) || Boolean(parsed.error)} onClick={() => void decide(true)}>
          approve
        </Button>
      </div>
    </article>
  );
}
