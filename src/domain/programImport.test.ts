import { describe, expect, it } from 'vitest';
import { exerciseNoteIdFor, noteReplyIdFor, planIdFor } from './ids';
import { RECORD_KINDS } from './kinds';
import { EXPORTED_KINDS, NOT_EXPORTED, remapForImport, type ImportRecords, type ProgramExport } from './programImport';
import type { Exercise, SetLog, SetPlan } from './types';

/*
 * A file of a program with history: press was swapped out for arnold press in week 2, a quick
 * swap stood in for squat in week 1, and press has an older removed plan in the same slot as a
 * live one.
 */
const stamp = { createdAt: 5, updatedAt: 5 };
const ex = (over: Partial<Exercise> & Pick<Exercise, 'id' | 'name'>): Exercise => ({
  ...stamp,
  programId: 'p',
  dayId: 'd',
  order: 0,
  metric: 'weight_reps',
  repRange: '8-12',
  defaultSets: 1,
  progression: { type: 'none', increment: 0, unit: 'lb' },
  restSeconds: 60,
  weekSetCounts: {},
  activeFromWeek: 1,
  ...over,
});
const plan = (id: string, exerciseId: string, week: number, over: Partial<SetPlan> = {}): SetPlan => ({ id, ...stamp, programId: 'p', exerciseId, week, setNumber: 1, ...over });
const log = (id: string, exerciseId: string, setPlanId: string, week: number): SetLog => ({ id, ...stamp, programId: 'p', exerciseId, setPlanId, week, date: 1, done: true, actualWeight: 50, actualReps: 10 });

const file: ProgramExport = {
  format: 'liftlog',
  version: 1,
  exportedAt: '2026-01-01T00:00:00.000Z',
  program: { id: 'p', ...stamp, name: 'block', weeks: 2, notes: '', isTemplate: false, draft: true },
  days: [{ id: 'd', ...stamp, programId: 'p', name: 'push', order: 0, type: 'strength' }],
  exercises: [
    ex({ id: 'press', name: 'press', activeUntilWeek: 1, replacedById: 'arnold' }),
    ex({ id: 'arnold', name: 'arnold press', activeFromWeek: 2 }),
    ex({ id: 'squat', name: 'squat', order: 1 }),
    ex({ id: 'hack', name: 'hack squat', order: 1.5, activeUntilWeek: 1, swapOf: 'squat' }),
  ],
  setPlans: [
    // An old removed plan first, in the same slot as the live one after it.
    plan('old', 'press', 1, { deletedAt: 3 }),
    plan('live', 'press', 1),
    plan('a2', 'arnold', 2),
    plan('h1', 'hack', 1),
  ],
  setLogs: [log('l-old', 'press', 'old', 1), log('l-live', 'press', 'live', 1), log('l-h', 'hack', 'h1', 1)],
  exerciseNotes: [{ id: 'press:w1:note', ...stamp, programId: 'p', exerciseId: 'press', week: 1, text: 'heavy' }],
  noteReplies: [{ id: 'press:w1:reply', ...stamp, programId: 'p', exerciseId: 'press', week: 1, text: 'nice' }],
};

const ids = () => {
  let n = 0;
  return () => `n${++n}`;
};
const remap = (data: ProgramExport = file, newId = ids()): ImportRecords => remapForImport(data, { newId, now: 1_000 });
const named = (r: ImportRecords, name: string) => r.exercises.find((e) => e.name === name)!;
const allIds = (r: ImportRecords) => [r.program, ...r.days, ...r.exercises, ...r.setPlans, ...r.setLogs, ...r.exerciseNotes, ...r.noteReplies, ...r.workouts].map((x) => x.id);
const oldIds = new Set(allIds({ ...file, exerciseNotes: file.exerciseNotes!, noteReplies: file.noteReplies!, workouts: file.workouts ?? [] }));

describe('remapForImport', () => {
  it('keeps every record, history included, under new ids', () => {
    const r = remap();
    expect([r.days, r.exercises, r.setPlans, r.setLogs, r.exerciseNotes, r.noteReplies].map((x) => x.length)).toEqual([1, 4, 4, 3, 1, 1]);
    for (const id of allIds(r)) expect(oldIds.has(id)).toBe(false);
    expect(new Set(allIds(r)).size).toBe(allIds(r).length);
  });

  it('remaps every reference', () => {
    const r = remap();
    const pid = r.program.id;
    for (const x of [...r.days, ...r.exercises, ...r.setPlans, ...r.setLogs, ...r.exerciseNotes, ...r.noteReplies]) expect(x.programId).toBe(pid);
    const exIds = new Set(r.exercises.map((e) => e.id));
    expect(r.exercises.every((e) => e.dayId === r.days[0]!.id)).toBe(true);
    expect(named(r, 'press').replacedById).toBe(named(r, 'arnold press').id);
    expect(named(r, 'hack squat').swapOf).toBe(named(r, 'squat').id);
    for (const p of r.setPlans) expect(exIds.has(p.exerciseId)).toBe(true);
    const planIds = new Set(r.setPlans.map((p) => p.id));
    for (const l of r.setLogs) {
      expect(exIds.has(l.exerciseId)).toBe(true);
      expect(planIds.has(l.setPlanId)).toBe(true);
    }
  });

  it('gives plans their slot ids, live plans first; a clash gets a fresh id and its logs follow it', () => {
    const r = remap();
    const press = named(r, 'press').id;
    const live = r.setPlans.find((p) => p.exerciseId === press && p.deletedAt === undefined)!;
    const removed = r.setPlans.find((p) => p.exerciseId === press && p.deletedAt !== undefined)!;
    expect(live.id).toBe(planIdFor(press, 1, 1));
    expect(removed.id).not.toBe(live.id);
    expect(r.setLogs.find((l) => l.actualWeight === 50 && l.setPlanId === live.id)).toBeDefined();
    const logOf = (planId: string) => r.setLogs.filter((l) => l.setPlanId === planId);
    expect(logOf(live.id)).toHaveLength(1);
    expect(logOf(removed.id)).toHaveLength(1);
    expect(r.setPlans.find((p) => p.exerciseId === named(r, 'arnold press').id)!.id).toBe(planIdFor(named(r, 'arnold press').id, 2, 1));
  });

  it('gives notes and replies the ids for their exercise and week', () => {
    const r = remap();
    const press = named(r, 'press').id;
    expect(r.exerciseNotes[0]).toMatchObject({ id: exerciseNoteIdFor(press, 1), exerciseId: press, text: 'heavy' });
    expect(r.noteReplies[0]).toMatchObject({ id: noteReplyIdFor(press, 1), exerciseId: press, text: 'nice' });
  });

  it('imports a file from before notes and replies', () => {
    const { exerciseNotes: _n, noteReplies: _r, ...older } = file;
    const r = remap(older);
    expect(r.exerciseNotes).toEqual([]);
    expect(r.noteReplies).toEqual([]);
    expect(r.exercises).toHaveLength(4);
  });

  it('is never a draft, and is stamped now', () => {
    const r = remap();
    expect('draft' in r.program).toBe(false);
    expect(r.program).toMatchObject({ name: 'block', createdAt: 1_000, updatedAt: 1_000 });
    expect(r.setLogs.every((l) => l.updatedAt === 1_000 && l.createdAt === 5)).toBe(true);
  });

  it('gives two separate programs when the same file is imported twice', () => {
    const newId = ids();
    const a = remap(file, newId);
    const b = remap(file, newId);
    expect(b.program.id).not.toBe(a.program.id);
    const first = new Set(allIds(a));
    expect(allIds(b).some((id) => first.has(id))).toBe(false);
  });
});

describe('the program export', () => {
  it('takes a side on every space kind: exported, or not with a reason', () => {
    for (const k of RECORD_KINDS) {
      const exported = EXPORTED_KINDS.includes(k);
      const reason = NOT_EXPORTED[k];
      expect(exported !== (reason !== undefined), `${k}: exported, or listed as not`).toBe(true);
      if (reason !== undefined) expect(reason.length, k).toBeGreaterThan(0);
    }
    expect(NOT_EXPORTED).toEqual({ programStates: 'an imported program starts inactive' });
  });
});
