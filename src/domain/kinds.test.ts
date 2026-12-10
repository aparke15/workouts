import { describe, expect, it } from 'vitest';
import { ACCOUNT_KINDS, KINDS, RECORD_KINDS, STRUCTURE_KINDS, TRAINED_KINDS, programOf, refsOf, type RecordKind } from './kinds';
import { LIMITS } from './checks';
import { isValidRecord } from './validate';

const at = { createdAt: 1, updatedAt: 1 };
const progression = { type: 'none', increment: 0, unit: 'lb' };

/** One valid record of each space kind, all in program `p`. */
const VALID: Record<RecordKind, Record<string, unknown>> = {
  programs: { id: 'p', name: 'block', weeks: 6, isTemplate: false, ...at },
  days: { id: 'd', programId: 'p', name: 'push', order: 0, type: 'strength', ...at },
  exercises: {
    id: 'e',
    programId: 'p',
    dayId: 'd',
    name: 'squat',
    order: 0,
    metric: 'weight_reps',
    repRange: '8-12',
    defaultSets: 3,
    progression,
    restSeconds: 90,
    weekSetCounts: {},
    activeFromWeek: 1,
    ...at,
  },
  setPlans: { id: 's', programId: 'p', exerciseId: 'e', week: 1, setNumber: 1, ...at },
  setLogs: { id: 'l', programId: 'p', exerciseId: 'e', setPlanId: 's', week: 1, date: 1, done: true, ...at },
  exerciseNotes: { id: 'n', programId: 'p', exerciseId: 'e', week: 1, text: 'felt heavy', ...at },
  noteReplies: { id: 'r', programId: 'p', exerciseId: 'e', week: 1, text: 'good', ...at },
  workouts: { id: 'w', programId: 'p', dayId: 'd', week: 1, startedAt: 1, endedAt: 2, activeMs: 1, ...at },
  programStates: { id: 'ps', programId: 'p', status: 'active', ...at },
};

/** Id fields that don't point at another record. */
const NOT_REFS = ['supersetId'];

/**
 * The fields a kind's check reads that hold an id: a short string passes, an empty or overlong
 * one fails (checks.ts `id`). Found by reading a valid record through a proxy, then trying each
 * field the check read.
 */
function idFields(k: RecordKind): string[] {
  const read = new Set<string>();
  KINDS[k].check(new Proxy(VALID[k], { get: (o, f: string) => (read.add(f), o[f]) }));
  const passes = (f: string, v: unknown) => KINDS[k].check({ ...VALID[k], [f]: v });
  return [...read].filter((f) => passes(f, 'x') && !passes(f, '') && !passes(f, 'x'.repeat(LIMITS.id + 1)));
}

describe('record kinds', () => {
  it('gives every space kind a role, and no account kind one', () => {
    for (const k of RECORD_KINDS) expect(['structure', 'log', 'state'], k).toContain(KINDS[k].role);
    for (const k of ACCOUNT_KINDS) expect('role' in KINDS[k], k).toBe(false);
  });

  it('makes every space record other than a program name its program', () => {
    for (const k of RECORD_KINDS) {
      expect(isValidRecord(k, VALID[k]), k).toBe(true);
      expect(programOf(k, VALID[k] as never), k).toBe('p');
      if (k === 'programs') continue;
      const { programId: _, ...without } = VALID[k];
      expect(isValidRecord(k, without), k).toBe(false);
    }
  });

  it('counts set logs, workouts and exercise notes as training in a program, and four kinds as its structure', () => {
    expect([...TRAINED_KINDS].sort()).toEqual(['exerciseNotes', 'setLogs', 'workouts']);
    expect([...STRUCTURE_KINDS].sort()).toEqual(['days', 'exercises', 'programs', 'setPlans']);
  });

  it('names every id field a space kind checks as a reference, but its program', () => {
    for (const k of RECORD_KINDS) {
      const refs = Object.keys(refsOf(k));
      for (const target of Object.values(refsOf(k))) expect(RECORD_KINDS, k).toContain(target);
      expect(refs.sort(), k).toEqual(idFields(k).filter((f) => f !== 'programId' && !NOT_REFS.includes(f)).sort());
      for (const f of NOT_REFS) expect(refs, k).not.toContain(f);
    }
    expect(refsOf('exercises')).toEqual({ dayId: 'days', replacedById: 'exercises', swapOf: 'exercises' });
    expect(refsOf('setLogs')).toEqual({ exerciseId: 'exercises', setPlanId: 'setPlans' });
    expect(refsOf('programStates')).toEqual({ after: 'programs' });
  });

  it("accepts a set log's type and an exercise's last set, and nothing else in them", () => {
    for (const type of ['warmup', 'drop', 'failure', 'amrap']) expect(isValidRecord('setLogs', { ...VALID.setLogs, type }), type).toBe(true);
    for (const lastSet of ['amrap', 'drop', 'failure']) expect(isValidRecord('exercises', { ...VALID.exercises, lastSet }), lastSet).toBe(true);
    expect(isValidRecord('setLogs', { ...VALID.setLogs, type: 'cooldown' })).toBe(false);
    expect(isValidRecord('exercises', { ...VALID.exercises, lastSet: 'warmup' })).toBe(false);
  });
});
