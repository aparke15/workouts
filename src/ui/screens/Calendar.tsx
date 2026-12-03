import { useLiveQuery } from 'dexie-react-hooks';
import { useState } from 'react';
import { db } from '../../db/db';
import type { CalendarMark, MarkColor, Workout } from '../../domain/types';
import { useAccountSettings } from '../hooks';
import { Button, Header } from '../components/ui';
import { fmtDuration } from '../components/WorkoutBar';
import { cx } from '../format';
import { go } from '../router';

/*
 * Days with a finished workout get a mark. The mark is one place (`Mark`) so it can become
 * customizable later.
 */

const dayKey = (t: number | Date): string => {
  const d = new Date(t);
  return `${d.getFullYear()}-${d.getMonth() + 1}-${d.getDate()}`;
};

const fromKey = (k: string): Date => {
  const [y = 0, m = 1, d = 1] = k.split('-').map(Number);
  return new Date(y, m - 1, d);
};

interface Done {
  workout: Workout;
  dayName: string;
  programName: string;
}

/** Finished workouts in this space, by local calendar day. */
function useWorkoutsByDay(): Map<string, Done[]> | undefined {
  return useLiveQuery(async () => {
    const [workouts, days, programs] = await Promise.all([db.workouts.toArray(), db.days.toArray(), db.programs.toArray()]);
    const dayNames = new Map(days.map((d) => [d.id, d.name]));
    const programNames = new Map(programs.map((p) => [p.id, p.name]));
    const out = new Map<string, Done[]>();
    for (const w of workouts.filter((x) => x.deletedAt === undefined).sort((a, b) => a.endedAt - b.endedAt)) {
      const k = dayKey(w.endedAt);
      out.set(k, [...(out.get(k) ?? []), { workout: w, dayName: dayNames.get(w.dayId) ?? 'workout', programName: programNames.get(w.programId) ?? '' }]);
    }
    return out;
  }, []);
}

const MARK_BG: Record<MarkColor, string> = {
  green: 'bg-hit',
  blue: 'bg-sky-400',
  orange: 'bg-orange-400',
  pink: 'bg-pink-400',
  purple: 'bg-violet-400',
  white: 'bg-ink',
};

/** How a day with a workout looks: a colored dot or an emoji, as the account chose. */
export function Mark({ count, mark }: { count: number; mark?: CalendarMark }) {
  const emoji = mark?.kind === 'emoji';
  if (count === 0) return <span className={emoji ? 'h-4' : 'h-2'} aria-hidden />;
  const label = `${count} workout${count === 1 ? '' : 's'}`;
  if (mark?.kind === 'emoji') {
    return (
      <span className="h-4 text-xs leading-4" role="img" aria-label={label}>
        {mark.emoji}
      </span>
    );
  }
  return <span className={cx('h-2 w-2 rounded-full', MARK_BG[mark?.kind === 'color' ? mark.color : 'green'])} role="img" aria-label={label} />;
}

const LETTERS = ['s', 'm', 't', 'w', 't', 'f', 's'];

function startOfWeek(d: Date): Date {
  const s = new Date(d.getFullYear(), d.getMonth(), d.getDate());
  s.setDate(s.getDate() - s.getDay());
  return s;
}

const addDays = (d: Date, n: number) => new Date(d.getFullYear(), d.getMonth(), d.getDate() + n);

/** This week at a glance, for today's screen. */
export function WeekStrip() {
  const byDay = useWorkoutsByDay();
  const mark = useAccountSettings()?.mark;
  const start = startOfWeek(new Date());
  const todayKey = dayKey(new Date());
  return (
    <button
      type="button"
      onClick={() => go({ name: 'calendar' })}
      className="flex w-full items-center gap-2 rounded-2xl border border-line bg-panel px-3 py-2 text-left"
      aria-label="calendar"
    >
      <span className="grid flex-1 grid-cols-7">
        {Array.from({ length: 7 }, (_, i) => {
          const d = addDays(start, i);
          const k = dayKey(d);
          return (
            <span key={k} className="flex flex-col items-center gap-1">
              <span className="text-xs uppercase text-dim">{LETTERS[i]}</span>
              <span className={cx('flex h-7 w-7 items-center justify-center rounded-full text-sm font-semibold', k === todayKey && 'bg-ink text-on-ink')}>{d.getDate()}</span>
              <Mark count={byDay?.get(k)?.length ?? 0} mark={mark} />
            </span>
          );
        })}
      </span>
      <span className="text-2xl text-dim">›</span>
    </button>
  );
}

export function CalendarScreen() {
  const byDay = useWorkoutsByDay();
  const mark = useAccountSettings()?.mark;
  const now = new Date();
  const [month, setMonth] = useState(() => new Date(now.getFullYear(), now.getMonth(), 1));
  const [selected, setSelected] = useState(dayKey(now));
  const first = startOfWeek(month);
  const weeks = Math.ceil((month.getDay() + new Date(month.getFullYear(), month.getMonth() + 1, 0).getDate()) / 7);
  const todayKey = dayKey(now);
  const inMonth = [...(byDay?.entries() ?? [])].filter(([k]) => k.startsWith(`${month.getFullYear()}-${month.getMonth() + 1}-`));
  const count = inMonth.reduce((n, [, v]) => n + v.length, 0);
  const shift = (n: number) => setMonth(new Date(month.getFullYear(), month.getMonth() + n, 1));
  const picked = byDay?.get(selected) ?? [];

  return (
    <>
      <Header title="calendar" sub={`${count} workout${count === 1 ? '' : 's'} this month`} />
      <main className="flex flex-col gap-4 p-4">
        <div className="flex items-center gap-2">
          <Button size="sm" variant="ghost" label="previous month" onClick={() => shift(-1)}>
            ‹
          </Button>
          <div className="flex-1 text-center text-lg font-bold">{month.toLocaleDateString([], { month: 'long', year: 'numeric' })}</div>
          <Button size="sm" variant="ghost" label="next month" onClick={() => shift(1)}>
            ›
          </Button>
        </div>
        <div className="grid grid-cols-7 gap-y-2">
          {LETTERS.map((l, i) => (
            <div key={i} className="text-center text-xs uppercase text-dim">
              {l}
            </div>
          ))}
          {Array.from({ length: weeks * 7 }, (_, i) => {
            const d = addDays(first, i);
            const k = dayKey(d);
            const other = d.getMonth() !== month.getMonth();
            return (
              <button
                key={k}
                type="button"
                onClick={() => setSelected(k)}
                aria-pressed={k === selected}
                aria-label={d.toLocaleDateString([], { month: 'long', day: 'numeric' })}
                className={cx('flex flex-col items-center gap-1 rounded-xl py-1', other && 'opacity-30', k === selected && 'bg-raised')}
              >
                <span className={cx('flex h-8 w-8 items-center justify-center rounded-full font-semibold', k === todayKey && 'bg-ink text-on-ink')}>{d.getDate()}</span>
                <Mark count={byDay?.get(k)?.length ?? 0} mark={mark} />
              </button>
            );
          })}
        </div>
        <section className="flex flex-col gap-2">
          <div className="text-sm font-semibold uppercase tracking-wide text-dim">
            {fromKey(selected).toLocaleDateString([], { weekday: 'long', month: 'long', day: 'numeric' })}
          </div>
          {picked.length === 0 && <div className="text-dim">no workouts.</div>}
          {picked.map(({ workout, dayName, programName }) => (
            <div key={workout.id} className="flex items-baseline gap-2 rounded-2xl border border-line bg-panel p-3">
              <span className="min-w-0 flex-1">
                <span className="block font-bold">{dayName}</span>
                <span className="text-sm text-dim">
                  {programName} · week {workout.week}
                </span>
              </span>
              <span className="tabular-nums text-dim">{fmtDuration(workout.activeMs)}</span>
            </div>
          ))}
        </section>
      </main>
    </>
  );
}
