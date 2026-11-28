import { describe, expect, it } from 'vitest';
import { currentWeek, nextDay } from '../domain/progress';
import { dayFromSheetName, num, sheetsToProgram } from './sheetProgram';
import { parseRef, type Cell, type Sheet } from './xlsx';

/** Builds a sheet from { "A1": value } so fixtures read like the spreadsheet. */
function sheet(name: string, cells: Record<string, Cell>): Sheet {
  const rows: Cell[][] = [];
  for (const [ref, v] of Object.entries(cells)) {
    const [r, c] = parseRef(ref);
    (rows[r] ??= [])[c] = v;
  }
  const width = Math.max(0, ...Array.from(rows, (r) => r?.length ?? 0));
  return { name, rows: Array.from({ length: rows.length }, (_, i) => Array.from({ length: width }, (_, j) => rows[i]?.[j] ?? null)) };
}

const header = {
  B1: 'goal', D1: 'week 1', H1: 'week 2',
  E2: 'weight', I2: 'weight',
  B3: 'sets', C3: 'reps/time', D3: 'set', E3: 'goal', F3: 'actual', G3: 'reps/time', H3: 'set', I3: 'goal', J3: 'actual', K3: 'reps/time',
};

// Synthetic data in the same layout as the real training sheet.
const strength = sheet('Strength X (Monday-ish)', {
  ...header,
  A4: 'Goblet Squat', B4: 2, C4: '8-12',
  D4: 1, E4: 30, F4: 35, G4: 12, H4: 1, J4: 40, K4: 10,
  D5: 2, E5: 30, F5: 35, G5: 11, H5: 2, // week 2 set 2 not done
  A6: 'Side Plank', B6: 2, C6: '20s-30s',
  D6: 1, E6: 'x', F6: 'x', G6: 25, H6: 1, I6: 'x', J6: 'x',
  D7: 2, E7: 'x', F7: 'x', G7: 30, H7: 2, I7: 'x', J7: 'x',
  A8: 'Back Extension', B8: 2, C8: '12-20',
  D8: 1, G8: 15, H8: 1,
  D9: 2, G9: 14, H9: 2,
  A10: 'Curl', B10: 1, C10: '8-12',
  D10: 1, E10: 10, F10: '10 ea', G10: 12, H10: 1,
});

const circuit = sheet('Cardio Y (Thursday-ish)', {
  C2: 'week 1', E2: 'week 2',
  C3: 'move', D3: 'rest', E3: 'move', F3: 'rest',
  B4: 'Jumping Jacks', C4: '30s', D4: '20s', E4: '40s', F4: '15s',
  B5: 'Burpees', C5: 'x', D5: 'x', E5: '40s', F5: '15s',
  C6: 'repeat x3', E6: 'repeat x4',
});

const note = sheet('Cardio Z', { A1: 'WALK THE DOG' });

let n = 0;
const convert = () => sheetsToProgram([strength, circuit, note], { name: 'test block', now: 1_000_000_000_000, newId: () => `id${++n}` });

describe('sheet import', () => {
  it('parses cells and names', () => {
    expect(num('10 ea')).toBe(10);
    expect(num('30s')).toBe(30);
    expect(num('x')).toBeUndefined();
    expect(dayFromSheetName('Strength A (Monday-ish)')).toEqual({ name: 'strength a', type: 'strength' });
    expect(dayFromSheetName('Cardio B (Thursday-ish)').type).toBe('cardio');
  });

  it('builds days and infers each exercise metric', () => {
    const p = convert();
    expect(p.program.weeks).toBe(2);
    expect(p.days.map((d) => [d.name, d.type])).toEqual([['strength x', 'strength'], ['cardio y', 'cardio'], ['cardio z', 'cardio']]);
    expect(p.days[2]?.notes).toBe('walk the dog');
    const metric = Object.fromEntries(p.exercises.map((e) => [e.name, e.metric]));
    expect(metric).toEqual({ 'goblet squat': 'weight_reps', 'side plank': 'time', 'back extension': 'reps_only', curl: 'weight_reps', 'jumping jacks': 'time', burpees: 'time' });
  });

  it('turns actual numbers into done logs', () => {
    const p = convert();
    const squat = p.exercises.find((e) => e.name === 'goblet squat')!;
    expect(squat.startWeight).toBe(30);
    expect(squat.defaultSets).toBe(2);
    const logs = p.setLogs.filter((l) => l.exerciseId === squat.id && l.done).map((l) => [l.week, l.actualWeight, l.actualReps]);
    expect(logs).toEqual([[1, 35, 12], [1, 35, 11], [2, 40, 10]]);
    expect(p.setPlans.filter((s) => s.exerciseId === squat.id)).toHaveLength(4);

    const plank = p.exercises.find((e) => e.name === 'side plank')!;
    expect(p.setLogs.filter((l) => l.exerciseId === plank.id && l.done).map((l) => l.actualTime)).toEqual([25, 30]);
    const curl = p.exercises.find((e) => e.name === 'curl')!;
    expect(p.setLogs.find((l) => l.exerciseId === curl.id)?.actualWeight).toBe(10);
  });

  it('reads circuits as timed exercises with rounds as sets', () => {
    const p = convert();
    const jj = p.exercises.find((e) => e.name === 'jumping jacks')!;
    const burpees = p.exercises.find((e) => e.name === 'burpees')!;
    expect(jj).toMatchObject({ repRange: '40s', defaultSets: 4, restSeconds: 15, activeFromWeek: 1 });
    expect(burpees.activeFromWeek).toBe(2);
    expect(p.setPlans.filter((s) => s.exerciseId === jj.id).map((s) => [s.week, s.goalTime])).toEqual([[1, 30], [1, 30], [1, 30], [2, 40], [2, 40], [2, 40], [2, 40]]);
    expect(p.setLogs.filter((l) => l.exerciseId === jj.id && l.done)).toHaveLength(0);
  });

  it('marks blank cells and unlogged circuits as skipped, so every week is finished', () => {
    const p = convert();
    const squat = p.exercises.find((e) => e.name === 'goblet squat')!;
    const skipped = p.setLogs.filter((l) => l.exerciseId === squat.id && !l.done);
    expect(skipped.map((l) => [l.week, l.actualWeight, l.actualReps])).toEqual([[2, undefined, undefined]]);
    const logged = new Set(p.setLogs.map((l) => l.setPlanId));
    expect(p.setPlans.every((s) => logged.has(s.id))).toBe(true);
    expect(p.setLogs.filter((l) => !l.done)).toHaveLength(p.setPlans.length - p.setLogs.filter((l) => l.done).length);
    const snap = { weeks: p.program.weeks, days: p.days, exercises: p.exercises, plans: p.setPlans, logs: p.setLogs };
    expect(currentWeek(snap)).toBe(2);
    expect(nextDay(snap, 2)).toBeNull();
  });
});
