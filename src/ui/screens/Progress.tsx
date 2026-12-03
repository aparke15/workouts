import { useLiveQuery } from 'dexie-react-hooks';
import { useState } from 'react';
import { downloadText } from '../../db/io';
import { loadStatsInput } from '../../db/stats';
import { findInLibrary } from '../../domain/library';
import { formatSeconds } from '../../domain/repRange';
import { buildHistories, muscleWeek, recordsOf, setsCsv, weekStart, weekStreak, weeklySummary, type ExerciseHistory, type Session, type StatsInput } from '../../domain/stats';
import { BarChart, LineChart, Sparkline, type Point } from '../components/Chart';
import { useLibrary } from '../components/LibraryPicker';
import { ClientBodyWeight, MyBodyWeight } from '../components/Body';
import { useSyncStatus } from '../../sync/status';
import { Button, Empty, Header, Segmented } from '../components/ui';
import { fmtNum } from '../format';
import { run } from '../hooks';
import { go } from '../router';

/*
 * Progress, from what's been logged in this space. A trainer looking at a client's space sees
 * the client's progress.
 */

const WEEKS = 12;

function useStats(): StatsInput | undefined {
  return useLiveQuery(loadStatsInput, []);
}

const shortDate = (t: number) => new Date(t).toLocaleDateString([], { month: 'short', day: 'numeric' });
/** Time trained, for totals: "0m", "45m", "1h 5m". */
const fmtDuration = (ms: number): string => {
  const m = Math.round(ms / 60_000);
  return m < 60 ? `${m}m` : `${Math.floor(m / 60)}h ${m % 60}m`;
};
const plural = (n: number, w: string) => `${n} ${w}${n === 1 ? '' : 's'}`;

// ---------- the progress tab ----------

type WeekMeasure = 'workouts' | 'sets' | 'time';

export function ProgressScreen() {
  const stats = useStats();
  const [measure, setMeasure] = useState<WeekMeasure>('workouts');
  if (!stats) return null;
  const now = Date.now();
  const weeks = weeklySummary(stats, WEEKS, now);
  const streak = weekStreak(stats.workouts, now);
  const histories = [...buildHistories(stats).values()].sort((a, b) => b.sessions[b.sessions.length - 1]!.date - a.sessions[a.sessions.length - 1]!.date);
  const thisWeek = weeks[weeks.length - 1]!;
  const valueOf = (w: (typeof weeks)[number]) => (measure === 'workouts' ? w.workouts : measure === 'sets' ? w.sets : Math.round(w.activeMs / 60_000));
  const fmt = (v: number) => (measure === 'time' ? fmtDuration(v * 60_000) : String(v));
  const describe = (w: (typeof weeks)[number]) => (
    <>
      <span className="text-ink">week of {shortDate(w.start)}</span>
      <span>
        {plural(w.workouts, 'workout')} · {plural(w.sets, 'set')} · {fmtDuration(w.activeMs)}
      </span>
    </>
  );

  return (
    <>
      <Header title="progress" sub={streak > 0 ? `${plural(streak, 'week')} in a row` : 'no streak yet'} />
      <main className="flex flex-col gap-6 p-4">
        <section aria-label="this week" className="grid grid-cols-3 gap-2">
          <Tile label="workouts" value={String(thisWeek.workouts)} />
          <Tile label="sets" value={String(thisWeek.sets)} />
          <Tile label="time" value={fmtDuration(thisWeek.activeMs)} />
        </section>

        <section className="flex flex-col gap-3 rounded-2xl border border-line bg-panel p-4">
          <div className="text-sm font-semibold uppercase tracking-wide text-dim">last {WEEKS} weeks</div>
          <Segmented
            label="measure"
            value={measure}
            onChange={setMeasure}
            options={[
              { value: 'workouts', label: 'workouts' },
              { value: 'sets', label: 'sets' },
              { value: 'time', label: 'time' },
            ]}
          />
          <BarChart
            label={`${measure} per week, last ${WEEKS} weeks`}
            format={fmt}
            fallback={describe(thisWeek)}
            bars={weeks.map((w, k) => ({ key: w.start, value: valueOf(w), tick: shortDate(w.start), label: describe(w), current: k === weeks.length - 1 }))}
          />
        </section>

        <Muscles stats={stats} now={now} />

        <BodySection />

        <section className="flex flex-col gap-2">
          <h2 className="text-lg font-bold">exercises</h2>
          {histories.length === 0 ? (
            <Empty>log a workout and each exercise's progress shows up here.</Empty>
          ) : (
            <ul className="divide-y divide-line rounded-2xl border border-line bg-panel">
              {histories.map((h) => (
                <li key={h.key}>
                  <button type="button" className="flex w-full items-center gap-3 px-3 py-3 text-left" onClick={() => go({ name: 'exercise', key: h.key })}>
                    <span className="min-w-0 flex-1">
                      <span className="block truncate font-bold">{h.name}</span>
                      <span className="block truncate text-sm text-dim">
                        {latestLine(h)} · {plural(h.sessions.length, 'session')}
                      </span>
                    </span>
                    <Sparkline values={trend(h).map((p) => p.y)} />
                    <span className="text-xl text-dim">›</span>
                  </button>
                </li>
              ))}
            </ul>
          )}
        </section>

        {stats.logs.length > 0 && (
          <Button onClick={() => run(Promise.resolve().then(() => downloadText(`workout-sets-${new Date().toISOString().slice(0, 10)}.csv`, setsCsv(stats), 'text/csv')))}>
            export every set (csv)
          </Button>
        )}
      </main>
    </>
  );
}

function Tile({ label, value, sub = 'this week' }: { label: string; value: string; sub?: string }) {
  return (
    <div className="rounded-2xl border border-line bg-panel p-3">
      <div className="text-xs font-semibold uppercase tracking-wide text-dim">{label}</div>
      <div className="mt-1 text-2xl font-bold">{value}</div>
      <div className="text-xs text-dim">{sub}</div>
    </div>
  );
}

// ---------- body weight ----------

/** Your own body weight; on a client's space, theirs if they share it. */
function BodySection() {
  const s = useSyncStatus();
  const sp = s.space;
  if (sp && sp.role === 'trainer' && !sp.personal) return <ClientBodyWeight key={sp.id} name={sp.name} />;
  return <MyBodyWeight />;
}

// ---------- sets per muscle group ----------

/** Sets per muscle group in one week (this week first, step back up to WEEKS), from the exercise library's muscles. */
function Muscles({ stats, now }: { stats: StatsInput; now: number }) {
  const library = useLibrary();
  const [back, setBack] = useState(0);
  let start = weekStart(now);
  for (let i = 0; i < back; i++) start = weekStart(start - 86400_000);
  const m = muscleWeek(stats, (n) => findInLibrary(n, library), start);
  const top = m.muscles[0]?.sets ?? 0;
  const sub = back === 0 ? 'this week' : back === 1 ? 'last week' : `week of ${shortDate(start)}`;
  const sets = (n: number) => `${fmtNum(n)} ${n === 1 ? 'set' : 'sets'}`;
  const step = 'flex h-10 w-10 items-center justify-center rounded-xl border border-line bg-panel text-xl disabled:opacity-30';

  return (
    <section aria-label="sets per muscle" className="flex flex-col gap-3">
      <div className="flex items-center gap-2">
        <h2 className="flex-1 text-lg font-bold">muscles</h2>
        <button type="button" className={step} aria-label="earlier week" disabled={back >= WEEKS - 1} onClick={() => setBack(back + 1)}>
          ‹
        </button>
        <span className="w-28 text-center text-sm text-dim" aria-live="polite">
          {sub}
        </span>
        <button type="button" className={step} aria-label="later week" disabled={back === 0} onClick={() => setBack(back - 1)}>
          ›
        </button>
      </div>
      <div className="grid grid-cols-3 gap-2">
        <Tile label="muscles" value={String(m.muscles.length)} sub={sub} />
        <Tile label="sets" value={String(m.sets)} sub={sub} />
        <Tile label="exercises" value={String(m.exercises)} sub={sub} />
      </div>
      {m.muscles.length === 0 ? (
        <Empty>{m.sets === 0 ? `no sets ${sub} yet.` : "the library doesn't know what these exercises work yet."}</Empty>
      ) : (
        <ul className="flex flex-col gap-3 rounded-2xl border border-line bg-panel p-4">
          {m.muscles.map((x) => (
            <li key={x.muscle} aria-label={`${x.muscle}: ${sets(x.sets)}`}>
              <div className="flex items-baseline justify-between gap-2">
                <span className="font-semibold">{x.muscle}</span>
                <span className="text-sm text-dim">{sets(x.sets)}</span>
              </div>
              <div className="mt-1 h-2 overflow-hidden rounded-full bg-raised" aria-hidden>
                <div className="h-full rounded-full bg-hit" style={{ width: `${Math.max(4, (x.sets / top) * 100)}%` }} />
              </div>
              <div className="mt-1 truncate text-xs text-dim">{x.exercises.join(', ')}</div>
            </li>
          ))}
        </ul>
      )}
      <p className="text-xs text-dim">
        a set counts in full for an exercise's main muscle and as half for the others it works.
        {m.unknown.sets > 0 && ` ${sets(m.unknown.sets)} not counted, as the library doesn't know what ${m.unknown.names.join(', ')} ${m.unknown.names.length === 1 ? 'works' : 'work'}.`}
      </p>
    </section>
  );
}

const roundsText = (r: { rounds: number; reps?: number }) => `${r.rounds} round${r.rounds === 1 ? '' : 's'}${r.reps ? ` + ${r.reps}` : ''}`;

function setText(h: Pick<ExerciseHistory, 'metric' | 'unit'>, s: { weight?: number; reps?: number; time?: number; rounds?: number }): string {
  if (h.metric === 'interval') {
    if (s.rounds !== undefined) return roundsText({ rounds: s.rounds, reps: s.reps });
    if (s.reps !== undefined) return `${s.reps} reps`;
    return s.time === undefined ? 'done' : formatSeconds(s.time);
  }
  if (h.metric === 'time') return s.time === undefined ? '—' : formatSeconds(s.time);
  if (h.metric === 'reps_only' || s.weight === undefined || s.weight === 0) return `${s.reps ?? '?'} reps`;
  return `${fmtNum(s.weight)} ${h.unit} × ${s.reps ?? '?'}`;
}

function latestLine(h: ExerciseHistory): string {
  const s = h.sessions[h.sessions.length - 1]!;
  if (h.metric === 'time') return `best ${s.longest === undefined ? '—' : formatSeconds(s.longest)}`;
  if (h.metric === 'interval') return s.mostRounds ? `best ${roundsText(s.mostRounds)}` : s.mostReps !== undefined ? `best ${s.mostReps} reps` : s.longest !== undefined ? formatSeconds(s.longest) : 'done';
  if (s.top) return `top ${setText(h, s.top)}`;
  return `best ${s.mostReps ?? 0} reps`;
}

// ---------- one exercise ----------

type Series = 'e1rm' | 'top' | 'volume' | 'reps' | 'time' | 'rounds';

const SERIES: Record<Series, { label: string; of: (s: Session) => number | undefined; fmt: (h: ExerciseHistory, v: number) => string }> = {
  e1rm: { label: 'est. 1RM', of: (s) => s.best1rm, fmt: (h, v) => `${fmtNum(Math.round(v))} ${h.unit}` },
  top: { label: 'top set', of: (s) => s.top?.weight, fmt: (h, v) => `${fmtNum(v)} ${h.unit}` },
  volume: { label: 'volume', of: (s) => (s.volume > 0 ? s.volume : undefined), fmt: (h, v) => `${Math.round(v).toLocaleString()} ${h.unit}` },
  reps: { label: 'most reps', of: (s) => s.mostReps, fmt: (_, v) => `${v} reps` },
  time: { label: 'longest', of: (s) => s.longest, fmt: (_, v) => formatSeconds(v) },
  rounds: { label: 'rounds', of: (s) => s.mostRounds?.rounds, fmt: (_, v) => `${v} rounds` },
};

function seriesFor(h: ExerciseHistory): Series[] {
  const all: Series[] =
    h.metric === 'time' ? ['time'] : h.metric === 'reps_only' ? ['reps'] : h.metric === 'interval' ? ['rounds', 'reps', 'time'] : ['e1rm', 'top', 'volume', 'reps'];
  const has = all.filter((k) => h.sessions.some((s) => SERIES[k].of(s) !== undefined));
  return has.length ? has : all.slice(0, 1);
}

function points(h: ExerciseHistory, k: Series): Point[] {
  return h.sessions.flatMap((s) => {
    const y = SERIES[k].of(s);
    return y === undefined
      ? []
      : [
          {
            x: s.date,
            y,
            label: (
              <>
                <span className="text-ink">{shortDate(s.date)}</span>
                <span className="font-semibold text-ink">{SERIES[k].fmt(h, y)}</span>
                <span className="truncate">
                  {s.programName} · wk {s.week}
                </span>
              </>
            ),
          },
        ];
  });
}

/** The list's sparkline: the exercise's headline series. */
const trend = (h: ExerciseHistory) => points(h, seriesFor(h)[0]!);

export function ExerciseProgress({ exerciseKey }: { exerciseKey: string }) {
  const stats = useStats();
  const [picked, setPicked] = useState<Series | null>(null);
  if (!stats) return null;
  const h = buildHistories(stats).get(exerciseKey);
  if (!h) {
    return (
      <>
        <Header title="progress" back={{ name: 'progress' }} />
        <div className="p-4">
          <Empty>nothing logged for this exercise.</Empty>
        </div>
      </>
    );
  }
  const options = seriesFor(h);
  const series = picked && options.includes(picked) ? picked : options[0]!;
  const pts = points(h, series);
  const last = pts[pts.length - 1];
  const r = recordsOf(h);
  const records: [string, string, number][] = [];
  if (r.heaviest) records.push(['heaviest', setText(h, r.heaviest), r.heaviest.date]);
  if (r.best1rm) records.push(['best est. 1RM', `${fmtNum(Math.round(r.best1rm.value))} ${h.unit}`, r.best1rm.date]);
  if (r.mostReps) records.push(['most reps', `${r.mostReps.reps}`, r.mostReps.date]);
  if (r.longest && h.metric !== 'interval') records.push(['longest', formatSeconds(r.longest.seconds), r.longest.date]);
  if (r.mostRounds) records.push(['most rounds', roundsText(r.mostRounds), r.mostRounds.date]);
  if (r.volume) records.push(['most volume', `${Math.round(r.volume.value).toLocaleString()} ${h.unit}`, r.volume.date]);

  return (
    <>
      <Header title={h.name} sub={`${plural(h.sessions.length, 'session')} since ${shortDate(h.sessions[0]!.date)}`} back={{ name: 'progress' }} />
      <main className="flex flex-col gap-6 p-4">
        <section className="flex flex-col gap-3 rounded-2xl border border-line bg-panel p-4">
          {options.length > 1 && <Segmented label="chart" value={series} onChange={setPicked} options={options.map((k) => ({ value: k, label: SERIES[k].label }))} />}
          <LineChart label={`${h.name}: ${SERIES[series].label} per session`} points={pts} format={(v) => SERIES[series].fmt(h, v)} fallback={last && last.label} />
          {series === 'e1rm' && <p className="text-xs text-dim">estimated from sets of 12 reps or fewer (Epley formula).</p>}
        </section>

        {records.length > 0 && (
          <section className="flex flex-col gap-2">
            <h2 className="text-lg font-bold">personal records</h2>
            <ul className="grid grid-cols-2 gap-2">
              {records.map(([label, value, date]) => (
                <li key={label} className="rounded-2xl border border-line bg-panel p-3">
                  <div className="text-xs font-semibold uppercase tracking-wide text-dim">{label}</div>
                  <div className="mt-1 text-xl font-bold">{value}</div>
                  <div className="text-xs text-dim">{shortDate(date)}</div>
                </li>
              ))}
            </ul>
          </section>
        )}

        <section className="flex flex-col gap-2">
          <h2 className="text-lg font-bold">sessions</h2>
          <ul className="divide-y divide-line rounded-2xl border border-line bg-panel">
            {[...h.sessions].reverse().map((s) => (
              <li key={`${s.programId}-${s.week}-${s.date}`} className="flex flex-col gap-0.5 px-3 py-2.5">
                <div className="flex items-baseline gap-2">
                  <span className="font-semibold">{new Date(s.date).toLocaleDateString([], { weekday: 'short', month: 'short', day: 'numeric', year: 'numeric' })}</span>
                  <span className="min-w-0 flex-1 truncate text-right text-sm text-dim">
                    {s.programName} · wk {s.week}
                  </span>
                </div>
                <div className="text-sm tabular-nums text-dim">{s.sets.map((x) => setText(h, x)).join(', ')}</div>
              </li>
            ))}
          </ul>
        </section>
      </main>
    </>
  );
}
