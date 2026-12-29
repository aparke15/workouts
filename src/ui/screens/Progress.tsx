import { useLiveQuery } from 'dexie-react-hooks';
import { useEffect, useMemo, useState } from 'react';
import { downloadText } from '../../db/io';
import { loadStatsInput } from '../../db/stats';
import { findInLibrary } from '../../domain/library';
import { formatSeconds } from '../../domain/repRange';
import { bodySummary, emptyReason, heatOf, lastTrainedText, readout, setsText, type Drawn } from '../../domain/bodyMap';
import { buildHistories, muscleLastTrained, muscleWeek, setsCsv, weekStart, weekStreak, weeklySummary, type ExerciseHistory, type Session, type StatsInput } from '../../domain/stats';
import { BodyMap, MuscleCloseUp } from '../components/BodyMap';
import { BarChart, LineChart, Sparkline, type Point } from '../components/Chart';
import { useLibrary } from '../components/LibraryPicker';
import { HowToSheet, howToEntry } from '../howto';
import { ClientBodyWeight, MyBodyWeight } from '../components/Body';
import { useSyncStatus } from '../../sync/status';
import { Button, Empty, Header, Segmented } from '../components/ui';
import { fmtNum } from '../format';
import { run } from '../hooks';
import { go } from '../router';
import { latestLine, plural, recordRows, sessionSetsText, shortDate } from '../history';

/*
 * Progress, from what's been logged in this space. A trainer looking at a client's space sees
 * the client's progress.
 */

const WEEKS = 12;

function useStats(): StatsInput | undefined {
  return useLiveQuery(loadStatsInput, []);
}

const dayStart = (t: number): number => {
  const d = new Date(t);
  return new Date(d.getFullYear(), d.getMonth(), d.getDate()).getTime();
};

/** Redraws when a new day starts: at midnight (including a new week), or on coming back to an app left open since before it. */
function useNewDay(): void {
  const [day, setDay] = useState(() => dayStart(Date.now()));
  useEffect(() => {
    const check = () => setDay(dayStart(Date.now()));
    const next = new Date(day);
    next.setDate(next.getDate() + 1);
    // A second late, so a timer that's a little early doesn't still find the old day.
    const timer = setTimeout(check, Math.max(1000, next.getTime() - Date.now() + 1000));
    document.addEventListener('visibilitychange', check);
    return () => {
      clearTimeout(timer);
      document.removeEventListener('visibilitychange', check);
    };
  }, [day]);
}

/** Time trained, for totals: "0m", "45m", "1h 5m". */
const fmtDuration = (ms: number): string => {
  const m = Math.round(ms / 60_000);
  return m < 60 ? `${m}m` : `${Math.floor(m / 60)}h ${m % 60}m`;
};

// ---------- the progress tab ----------

type WeekMeasure = 'workouts' | 'sets' | 'time';

export function ProgressScreen() {
  const stats = useStats();
  const spaceId = useSyncStatus().space?.id;
  useNewDay();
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

        <Muscles key={spaceId} stats={stats} now={now} />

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

/** What the list says when no muscle has sets (see emptyReason). */
const EMPTY_WEEK = {
  none: (when: string) => `no sets ${when} yet.`,
  unknown: () => "the library doesn't know what these exercises work yet.",
  cardio: (when: string) => `only cardio ${when}, which doesn't count toward a muscle.`,
  stretches: (when: string) => `only stretches ${when}, which don't count toward a muscle.`,
  cardio_stretches: (when: string) => `only cardio and stretches ${when}, which don't count toward a muscle.`,
};

/** A picked row or chip. Ink, as the raised color is too faint against the card. */
const PICKED = 'ring-2 ring-ink';

/** Sets per muscle group in one week (this week first, step back up to WEEKS), from the exercise library's muscles. */
function Muscles({ stats, now }: { stats: StatsInput; now: number }) {
  const library = useLibrary();
  const [back, setBack] = useState(0);
  let start = weekStart(now);
  for (let i = 0; i < back; i++) start = weekStart(start - 86400_000);
  const lastTrained = useMemo(() => muscleLastTrained(stats, (n) => findInLibrary(n, library)), [stats, library]);
  const m = useMemo(() => muscleWeek(stats, (n) => findInLibrary(n, library), start), [stats, library, start]);
  const lastText = (muscle: Drawn): string | undefined => (back === 0 ? lastTrainedText(lastTrained.get(muscle), now) : undefined);
  const empty = emptyReason(m);
  const top = m.muscles[0]?.sets ?? 0;
  const sub = back === 0 ? 'this week' : back === 1 ? 'last week' : `week of ${shortDate(start)}`;
  const heat = heatOf(m);
  // The pick belongs to the week it was made in: it also goes when a new week starts.
  const [pick, setPick] = useState<{ start: number; muscle: Drawn } | null>(null);
  const picked = pick?.start === start ? pick.muscle : null;
  const toggle = (muscle: Drawn | null) => setPick(muscle === null || muscle === picked ? null : { start, muscle });
  const none = heat.filter((h) => h.sets === 0);
  const show = (weeksBack: number) => {
    setBack(weeksBack);
    setPick(null);
  };
  const step = 'flex h-10 w-10 items-center justify-center rounded-xl border border-line bg-panel text-xl disabled:opacity-30';

  return (
    <section aria-label="sets per muscle" className="flex flex-col gap-3">
      <div className="flex items-center gap-2">
        <h2 className="flex-1 text-lg font-bold">muscles</h2>
        <button type="button" className={step} aria-label="earlier week" disabled={back >= WEEKS - 1} onClick={() => show(back + 1)}>
          ‹
        </button>
        <span className="w-28 text-center text-sm text-dim" aria-live="polite">
          {sub}
        </span>
        <button type="button" className={step} aria-label="later week" disabled={back === 0} onClick={() => show(back - 1)}>
          ›
        </button>
      </div>
      <div className="grid grid-cols-3 gap-2">
        <Tile label="muscles" value={String(m.muscles.length)} sub={sub} />
        <Tile label="sets" value={String(m.sets)} sub={sub} />
        <Tile label="exercises" value={String(m.exercises)} sub={sub} />
      </div>
      <BodyMap heat={heat} picked={picked} onPick={toggle} label={bodySummary(m, sub)} readout={readout(m, picked, sub, picked ? lastText(picked) : undefined)} />
      {empty && <Empty>{EMPTY_WEEK[empty](sub)}</Empty>}
      {!empty && (
        <ul className="flex flex-col gap-1 rounded-2xl border border-line bg-panel p-2">
          {m.muscles.map((x) => {
            const when = lastText(x.muscle as Drawn);
            return (
              <li key={x.muscle}>
                <button
                  type="button"
                  aria-pressed={picked === x.muscle}
                  aria-label={when ? `${x.muscle}: ${setsText(x.sets)}, last trained ${when}` : `${x.muscle}: ${setsText(x.sets)}`}
                  onClick={() => toggle(x.muscle as Drawn)}
                  className={`flex min-h-11 w-full items-center gap-3 rounded-xl p-2 text-left ${picked === x.muscle ? PICKED : ''}`}
                >
                  {/* muscleWeek leaves cardio out, so every muscle here has a place on the body. */}
                  <MuscleCloseUp muscle={x.muscle as Drawn} />
                  <div className="min-w-0 flex-1">
                    <div className="flex items-baseline justify-between gap-2">
                      <span className="font-semibold">{x.muscle}</span>
                      <span className="text-sm text-dim">{setsText(x.sets)}</span>
                    </div>
                    <div className="mt-1 h-2 overflow-hidden rounded-full bg-raised" aria-hidden>
                      <div className="h-full rounded-full bg-hit" style={{ width: `${Math.max(4, (x.sets / top) * 100)}%` }} />
                    </div>
                    <div className="mt-1 flex items-baseline justify-between gap-2 text-xs text-dim">
                      <span className="min-w-0 truncate">{x.exercises.join(', ')}</span>
                      {when && <span className="shrink-0">{when}</span>}
                    </div>
                  </div>
                </button>
              </li>
            );
          })}
        </ul>
      )}
      {none.length > 0 && (
        <div role="group" aria-label="no sets" className="flex flex-col gap-2">
          <div aria-hidden className="text-xs font-semibold uppercase tracking-wide text-dim">
            no sets
          </div>
          <ul className="grid grid-cols-2 gap-2">
            {none.map((h) => {
              const when = lastText(h.muscle);
              return (
                <li key={h.muscle}>
                  <button
                    type="button"
                    aria-pressed={picked === h.muscle}
                    onClick={() => toggle(h.muscle)}
                    className={`flex min-h-11 w-full flex-col justify-center gap-0.5 rounded-xl border border-line bg-panel px-3 py-1.5 text-left ${picked === h.muscle ? PICKED : ''}`}
                  >
                    <span className="text-sm leading-tight">{h.muscle}</span>
                    {when && <span className="text-xs leading-tight text-dim">{when}</span>}
                  </button>
                </li>
              );
            })}
          </ul>
        </div>
      )}
      <p className="text-xs text-dim">
        a set counts in full for each of an exercise's main muscles and as half for the others it works. a jump or throw counts as half for all of them. warm-ups and stretches don't count.
        {m.unknown.sets > 0 && ` ${setsText(m.unknown.sets)} not counted, as the library doesn't know what ${m.unknown.names.join(', ')} ${m.unknown.names.length === 1 ? 'works' : 'work'}.`}
      </p>
    </section>
  );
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
  const library = useLibrary();
  const [picked, setPicked] = useState<Series | null>(null);
  const [showHowTo, setShowHowTo] = useState(false);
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
  const hasHowTo = h.metric !== 'interval' && howToEntry(h.name, library) !== undefined;
  const options = seriesFor(h);
  const series = picked && options.includes(picked) ? picked : options[0]!;
  const pts = points(h, series);
  const last = pts[pts.length - 1];
  const records = recordRows(h);

  return (
    <>
      <Header title={h.name} sub={`${plural(h.sessions.length, 'session')} since ${shortDate(h.sessions[0]!.date)}`} back={{ name: 'progress' }} />
      <main className="flex flex-col gap-6 p-4">
        <section className="flex flex-col gap-3 rounded-2xl border border-line bg-panel p-4">
          {options.length > 1 && <Segmented label="chart" value={series} onChange={setPicked} options={options.map((k) => ({ value: k, label: SERIES[k].label }))} />}
          <LineChart label={`${h.name}: ${SERIES[series].label} per session`} points={pts} format={(v) => SERIES[series].fmt(h, v)} fallback={last && last.label} />
          {series === 'e1rm' && <p className="text-xs text-dim">estimated from sets of 12 reps or fewer (Epley formula).</p>}
        </section>

        {hasHowTo && (
          <button
            type="button"
            onClick={() => setShowHowTo(true)}
            className="-mt-3 flex min-h-11 items-center justify-between rounded-2xl border border-line bg-panel px-4 text-left text-sm font-semibold text-dim active:bg-raised"
          >
            <span>how to</span>
            <span aria-hidden>›</span>
          </button>
        )}
        {hasHowTo && <HowToSheet open={showHowTo} onClose={() => setShowHowTo(false)} name={h.name} />}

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
                <div className="text-sm tabular-nums text-dim">{sessionSetsText(h, s.sets)}</div>
              </li>
            ))}
          </ul>
        </section>
      </main>
    </>
  );
}
