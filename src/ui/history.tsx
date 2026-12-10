import { useLiveQuery } from 'dexie-react-hooks';
import { useEffect, useMemo, useState } from 'react';
import { db } from '../db/db';
import { loadStatsInput } from '../db/stats';
import { countsAsWork, SET_TYPE_BADGES } from '../domain/setTypes';
import { historyFor, searchHistories, type QuickFill } from '../domain/history';
import { formatSeconds } from '../domain/repRange';
import { buildHistories, recordsOf, type ExerciseHistory, type LoggedSet, type Session, type StatsInput } from '../domain/stats';
import type { Metric } from '../domain/types';
import { useSyncStatus } from '../sync/status';
import { BottomSheet, Button, Empty, inputCls } from './components/ui';
import { cx, fmtNum } from './format';
import { useRoute } from './router';

/*
 * The history of the space on this phone (a client's, for a trainer on their space), shown
 * while writing a program: a line beside each exercise, a card on an exercise, a sheet with
 * everything, and on a wide screen a panel beside the editor.
 */

// ---------- text ----------

export const shortDate = (t: number) => new Date(t).toLocaleDateString([], { month: 'short', day: 'numeric' });
export const plural = (n: number, w: string) => `${n} ${w}${n === 1 ? '' : 's'}`;
export const roundsText = (r: { rounds: number; reps?: number }) => `${r.rounds} round${r.rounds === 1 ? '' : 's'}${r.reps ? ` + ${r.reps}` : ''}`;

export function setText(h: Pick<ExerciseHistory, 'metric' | 'unit'>, s: { weight?: number; reps?: number; time?: number; rounds?: number }): string {
  if (h.metric === 'interval') {
    if (s.rounds !== undefined) return roundsText({ rounds: s.rounds, reps: s.reps });
    if (s.reps !== undefined) return `${s.reps} reps`;
    return s.time === undefined ? 'done' : formatSeconds(s.time);
  }
  if (h.metric === 'time') return s.time === undefined ? '—' : formatSeconds(s.time);
  if (h.metric === 'reps_only' || s.weight === undefined || s.weight === 0) return `${s.reps ?? '?'} reps`;
  return `${fmtNum(s.weight)} ${h.unit} × ${s.reps ?? '?'}`;
}

/**
 * A session's sets with their types marked, warm-ups first: "W 95 lb × 5, 185 lb × 8, 185 lb × 11+,
 * D 150 lb × 9".
 */
export function sessionSetsText(h: Pick<ExerciseHistory, 'metric' | 'unit'>, sets: LoggedSet[]): string {
  const ordered = [...sets.filter((x) => x.type === 'warmup'), ...sets.filter((x) => x.type !== 'warmup')];
  return ordered.map((x) => (!x.type ? setText(h, x) : x.type === 'amrap' ? `${setText(h, x)}+` : `${SET_TYPE_BADGES[x.type].letter} ${setText(h, x)}`)).join(', ');
}

/** Whether a session had a work set: one with only warm-ups has no top set or best. */
const worked = (s: Session) => s.sets.some((x) => countsAsWork(x.type));

/** The last session in a few words: its top set, best time, rounds or reps. */
export function latestLine(h: ExerciseHistory): string {
  const s = h.sessions[h.sessions.length - 1]!;
  if (!worked(s)) return 'warm-ups only';
  if (h.metric === 'time') return `best ${s.longest === undefined ? '—' : formatSeconds(s.longest)}`;
  if (h.metric === 'interval')
    return s.mostRounds ? `best ${roundsText(s.mostRounds)}` : s.mostReps !== undefined ? `best ${s.mostReps} reps` : s.longest !== undefined ? formatSeconds(s.longest) : 'done';
  if (s.top) return `top ${setText(h, s.top)}`;
  return `best ${s.mostReps ?? 0} reps`;
}

/** The records worth showing for an exercise, as label, value and date. */
export function recordRows(h: ExerciseHistory): [string, string, number][] {
  const r = recordsOf(h);
  const out: [string, string, number][] = [];
  if (r.heaviest) out.push(['heaviest', setText(h, r.heaviest), r.heaviest.date]);
  if (r.best1rm) out.push(['best est. 1RM', `${fmtNum(Math.round(r.best1rm.value))} ${h.unit}`, r.best1rm.date]);
  if (r.mostReps) out.push(['most reps', `${r.mostReps.reps}`, r.mostReps.date]);
  if (r.longest && h.metric !== 'interval') out.push(['longest', formatSeconds(r.longest.seconds), r.longest.date]);
  if (r.mostRounds) out.push(['most rounds', roundsText(r.mostRounds), r.mostRounds.date]);
  if (r.volume) out.push(['most volume', `${Math.round(r.volume.value).toLocaleString()} ${h.unit}`, r.volume.date]);
  return out;
}

/** One line beside an exercise: "last 185 lb × 5 · Dec 1 · best 205 lb × 3". */
export function noteText(h: ExerciseHistory | undefined): string {
  if (!h || h.sessions.length === 0) return 'never done';
  const last = h.sessions[h.sessions.length - 1]!;
  const lastBit = `${latestLine(h).replace(/^(top|best) /, 'last ')} · ${shortDate(last.date)}`;
  const r = recordsOf(h);
  if (h.metric === 'weight_reps' && r.heaviest && (r.heaviest.weight !== last.top?.weight || r.heaviest.reps !== last.top?.reps))
    return `${lastBit} · best ${setText(h, r.heaviest)}`;
  return lastBit;
}

// ---------- data ----------

export interface SpaceHistory {
  stats: StatsInput;
  histories: Map<string, ExerciseHistory>;
}

/** Every exercise's history in the space on this phone, kept current. */
export function useHistories(): SpaceHistory | undefined {
  const stats = useLiveQuery(loadStatsInput, []);
  return useMemo(() => stats && { stats, histories: buildHistories(stats) }, [stats]);
}

/** Whose history it is: the client's on a trainer's client space, otherwise yours. */
export function useHistoryTitle(): string {
  const space = useSyncStatus().space;
  return space && space.role === 'trainer' && !space.personal ? `${space.name}'s history` : 'your history';
}

export interface Focus {
  name: string;
  metric: Metric;
}

// ---------- pieces ----------

/** Starting points from history, as buttons that fill a field. */
export function QuickFills({ fills, onPick, label }: { fills: QuickFill[]; onPick: (f: QuickFill) => void; label: string }) {
  if (fills.length === 0) return null;
  return (
    <div role="group" aria-label={label} className="flex flex-wrap gap-1.5">
      {fills.map((f) => (
        <button key={f.label} type="button" onClick={() => onPick(f)} className="h-9 rounded-full border border-line px-3 text-sm font-semibold active:bg-pressed">
          {f.label}
        </button>
      ))}
    </div>
  );
}

/** Records and recent sessions of one exercise. */
function ExerciseHistoryDetail({ h, sessions }: { h: ExerciseHistory; sessions: number }) {
  const records = recordRows(h).slice(0, 4);
  const recent = [...h.sessions].reverse().slice(0, sessions);
  return (
    <div className="flex flex-col gap-2">
      {records.length > 0 && (
        <ul aria-label={`${h.name} records`} className="grid grid-cols-2 gap-1.5">
          {records.map(([label, value, date]) => (
            <li key={label} className="rounded-xl border border-line bg-base px-2.5 py-2">
              <div className="text-[11px] font-semibold uppercase tracking-wide text-dim">{label}</div>
              <div className="font-bold">{value}</div>
              <div className="text-xs text-dim">{shortDate(date)}</div>
            </li>
          ))}
        </ul>
      )}
      <ul aria-label={`${h.name} sessions`} className="flex flex-col gap-1">
        {recent.map((s) => (
          <li key={`${s.programId}-${s.week}-${s.date}`} className="text-sm">
            <span className="font-semibold">{shortDate(s.date)}</span>
            <span className="text-dim">
              {' '}
              · {s.programName} wk {s.week}
            </span>
            <div className="tabular-nums text-dim">{sessionSetsText(h, s.sets)}</div>
          </li>
        ))}
      </ul>
      {h.sessions.length > sessions && <div className="text-xs text-dim">{plural(h.sessions.length - sessions, 'earlier session')} not shown.</div>}
    </div>
  );
}

/** On an exercise being edited: what was done before under this name. */
export function HistoryCard({ focus, onAll }: { focus: Focus; onAll: () => void }) {
  const data = useHistories();
  const title = useHistoryTitle();
  if (!data) return null;
  const h = historyFor(data.histories, focus.name, focus.metric);
  return (
    <section aria-label="exercise history" className="flex flex-col gap-2 rounded-2xl border border-line bg-panel p-4">
      <div className="flex items-baseline gap-2">
        <span className="flex-1 text-sm font-semibold uppercase tracking-wide text-dim">{title}</span>
        <button type="button" onClick={onAll} className="text-sm font-semibold text-dim">
          everything ›
        </button>
      </div>
      {h ? (
        <>
          <div className="text-sm">{noteText(h)}</div>
          <ExerciseHistoryDetail h={h} sessions={3} />
        </>
      ) : (
        <div className="text-sm text-dim">nothing logged as {focus.name} yet.</div>
      )}
    </section>
  );
}

/** Everything: when they last trained, and every exercise, searchable, the focused one open. */
export function HistoryPanel({ focus }: { focus?: Focus }) {
  const data = useHistories();
  const [query, setQuery] = useState('');
  const [open, setOpen] = useState<Set<string>>(new Set());
  if (!data) return null;
  const { stats, histories } = data;
  const focused = focus ? historyFor(histories, focus.name, focus.metric) : undefined;
  const list = searchHistories(histories.values(), query).filter((h) => h !== focused || query.trim());
  const now = Date.now();
  // Days with sets logged, not workouts: imported and quick-logged sets have no workout around them.
  const since = now - 28 * 86_400_000;
  const recent = new Set(stats.logs.filter((l) => l.done && countsAsWork(l.type) && l.date >= since).map((l) => new Date(l.date).toDateString())).size;
  const lastTrained = Math.max(0, ...[...histories.values()].map((h) => h.sessions.findLast(worked)?.date ?? 0));
  const toggle = (key: string) => setOpen((o) => (o.has(key) ? new Set([...o].filter((k) => k !== key)) : new Set([...o, key])));

  const row = (h: ExerciseHistory, expanded: boolean) => (
    <li key={h.key} className="flex flex-col gap-2 py-2.5">
      <button type="button" aria-expanded={expanded} onClick={() => toggle(h.key)} className="flex items-center gap-2 text-left">
        <span className="min-w-0 flex-1">
          <span className="block truncate font-bold">{h.name}</span>
          <span className="block truncate text-sm text-dim">
            {noteText(h)} · {plural(h.sessions.length, 'session')}
          </span>
        </span>
        <span aria-hidden className={cx('text-xl text-dim transition-transform', expanded && 'rotate-90')}>
          ›
        </span>
      </button>
      {expanded && <ExerciseHistoryDetail h={h} sessions={5} />}
    </li>
  );

  return (
    <div className="flex flex-col gap-3">
      <div className="text-sm text-dim">
        {lastTrained ? `last trained ${shortDate(lastTrained)}` : 'nothing logged yet'} · trained {plural(recent, 'day')} in the last 4 weeks
      </div>
      {focus && !query.trim() && (
        <section aria-label={`${focus.name} history`} className="rounded-2xl border border-line bg-base px-3">
          {focused ? <ul>{row(focused, !open.has(focused.key))}</ul> : <div className="py-3 text-sm text-dim">nothing logged as {focus.name} yet.</div>}
        </section>
      )}
      {histories.size > 0 && <input className={inputCls} aria-label="find an exercise" placeholder="find an exercise" value={query} onChange={(e) => setQuery(e.target.value)} />}
      {histories.size === 0 ? (
        <Empty>nothing logged in this space yet.</Empty>
      ) : list.length === 0 ? (
        query.trim() && <div className="text-sm text-dim">no exercise matches “{query.trim()}”.</div>
      ) : (
        <ul aria-label="exercises" className="divide-y divide-line">
          {list.map((h) => row(h, open.has(h.key)))}
        </ul>
      )}
    </div>
  );
}

/** The history as a sheet over the editor; the editor stays as it was underneath. */
export function HistorySheet({ open, onClose, focus }: { open: boolean; onClose: () => void; focus?: Focus }) {
  const title = useHistoryTitle();
  return (
    <BottomSheet open={open} onClose={onClose} title={title}>
      <HistoryPanel focus={focus} />
      <Button variant="primary" onClick={onClose}>
        done
      </Button>
    </BottomSheet>
  );
}

/** Opens the sheet. Hidden where the panel already sits beside the editor. */
export function HistoryButton({ onClick }: { onClick: () => void }) {
  return (
    <button type="button" onClick={onClick} className="h-10 shrink-0 rounded-full border border-line px-3 text-sm font-semibold active:bg-pressed min-[1200px]:hidden">
      history
    </button>
  );
}

const WIDE = '(min-width: 1200px)';

/** True on a screen wide enough for the panel beside the editor (it follows resizing). */
function useWide(): boolean {
  const [wide, setWide] = useState(() => typeof matchMedia === 'function' && matchMedia(WIDE).matches);
  useEffect(() => {
    if (typeof matchMedia !== 'function') return;
    const mq = matchMedia(WIDE);
    const on = () => setWide(mq.matches);
    mq.addEventListener('change', on);
    return () => mq.removeEventListener('change', on);
  }, []);
  return wide;
}

/** The editor screens where history helps. */
const EDITING = new Set(['edit', 'editDay', 'editExercise']);

/** On a wide screen, while editing: the history beside the editor, on the exercise being edited. */
export function HistoryDock() {
  const r = useRoute();
  const exerciseId = r.name === 'editExercise' ? r.exerciseId : undefined;
  const ex = useLiveQuery(async () => (exerciseId ? ((await db.exercises.get(exerciseId)) ?? null) : null), [exerciseId]);
  const title = useHistoryTitle();
  const wide = useWide();
  if (!wide || !EDITING.has(r.name)) return null;
  return (
    <aside
      aria-label={title}
      className="pt-safe fixed inset-y-0 left-[calc(50%+15rem)] z-10 w-[min(30rem,calc(50vw-16rem))] flex flex-col overflow-y-auto border-l border-line px-4 pb-24"
    >
      <h2 className="mb-3 mt-1 text-xl font-bold">{title}</h2>
      <HistoryPanel key={ex?.id ?? 'all'} focus={ex ? { name: ex.name, metric: ex.metric } : undefined} />
    </aside>
  );
}
