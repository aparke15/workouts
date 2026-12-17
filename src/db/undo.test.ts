import 'fake-indexeddb/auto';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { db, getSetting, setSetting, SHOWN_SPACE, spaceIdentity } from './db';
import { TEST_TEMPLATE } from './testFixtures';
import { createFromTemplate } from './templates';
import { clearLog, deleteProgram, getActiveProgramId, loadProgram, logSet, setActiveProgram, tx, type FullProgram } from './repo';
import { swap } from './swap';
import { deleteTimer, saveTimer } from './account';
import { undoable } from './undo';

type Row = Record<string, unknown>;

/** Every table's rows, without sync bookkeeping, keyed by table then primary key. */
async function snapshot(): Promise<Record<string, Map<string, Row>>> {
  const out: Record<string, Map<string, Row>> = {};
  for (const table of db.tables) {
    const pk = table.schema.primKey.keyPath as string;
    const rows = (await table.toArray()) as Row[];
    out[table.name] = new Map(rows.map(({ dirty: _d, updatedAt: _u, ...r }) => [String(r[pk]), r]));
  }
  return out;
}

/** The database as the app sees it: rows soft-deleted by an undo of their creation are gone. */
function liveSince(before: Record<string, Map<string, Row>>, after: Record<string, Map<string, Row>>) {
  const out: Record<string, Map<string, Row>> = {};
  for (const [name, rows] of Object.entries(after)) {
    out[name] = new Map([...rows].filter(([k, r]) => before[name]?.has(k) || r['deletedAt'] === undefined));
  }
  return out;
}

async function active(): Promise<FullProgram> {
  const id = await getActiveProgramId();
  const p = id ? await loadProgram(id) : undefined;
  if (!p) throw new Error('no active program');
  return p;
}

/** Counts writes to every table while `fn` runs. */
async function countWrites(fn: () => Promise<void>): Promise<number> {
  let n = 0;
  const bump = () => void n++;
  const subs = db.tables.map((t) => {
    t.hook('creating', bump);
    t.hook('updating', bump);
    t.hook('deleting', bump);
    return t;
  });
  try {
    await fn();
  } finally {
    for (const t of subs) {
      t.hook('creating').unsubscribe(bump);
      t.hook('updating').unsubscribe(bump);
      t.hook('deleting').unsubscribe(bump);
    }
  }
  return n;
}

let clock = 1_000_000;
beforeEach(async () => {
  vi.useFakeTimers({ toFake: ['Date'] });
  vi.setSystemTime(clock);
  await db.delete();
  await db.open();
  await setActiveProgram(await createFromTemplate(TEST_TEMPLATE, 'current program'));
});
afterEach(() => {
  vi.useRealTimers();
});
const tick = () => vi.setSystemTime((clock += 1000));

describe('undoable', () => {
  it.each(['{', 'null', '{"id":42}'])('allows local edits and undo with a damaged space setting %s', async raw => {
    const { program } = await active();
    await setSetting(SHOWN_SPACE, raw);
    expect((await spaceIdentity()).token).toBe('none');
    tick();
    const { undo } = await undoable(() => deleteProgram(program.id));
    tick();
    await undo();
    expect((await db.programs.get(program.id))?.deletedAt).toBeUndefined();
  });

  it('action → undo leaves the database as it was (deleting a program)', async () => {
    const p = await active();
    const before = await snapshot();
    tick();
    const { undo } = await undoable(() => deleteProgram(p.program.id));
    expect((await db.programs.get(p.program.id))?.deletedAt).toBeDefined();
    tick();
    await undo();
    expect(await snapshot()).toEqual(before);
    // Reverted as a new edit, so it reaches other phones.
    const restored = await db.recordTable('programs').get(p.program.id);
    expect(restored?.updatedAt).toBe(clock);
    expect(restored?.dirty).toBe(1);
  });

  it('soft-deletes the synced rows an action created', async () => {
    const p = await active();
    const squat = p.exercises.find((e) => e.name === 'dumbbell back squat');
    if (!squat) throw new Error('no squat');
    // With history, a swap makes a new exercise (and new plans) from the next week.
    await logSet(p.plans.find((x) => x.exerciseId === squat.id && x.week === 1)!.id, { weight: 65, reps: 12 });
    const before = await snapshot();
    tick();
    const { value: nid, undo } = await undoable(() => swap(squat.id, 'goblet squat'));
    expect(nid).not.toBe(squat.id);
    tick();
    await undo();
    const after = await snapshot();
    expect(after['exercises']!.get(nid)?.['deletedAt']).toBe(clock);
    expect(liveSince(before, after)).toEqual(before);
  });

  it('keeps a set logged between the action and the undo', async () => {
    const p = await active();
    const [a, b] = p.plans.filter((x) => x.week === 1 && p.exercises.find((e) => e.name === 'dumbbell back squat')?.id === x.exerciseId);
    await logSet(a!.id, { weight: 65, reps: 12 });
    tick();
    const { undo } = await undoable(() => clearLog(a!.id));
    tick();
    await logSet(b!.id, { weight: 65, reps: 10 });
    tick();
    await undo();
    const logs = (await active()).logs;
    expect(logs.find((l) => l.setPlanId === a!.id)?.actualReps).toBe(12);
    expect(logs.find((l) => l.setPlanId === b!.id)?.actualReps).toBe(10);
  });

  it('puts back and removes local-only rows (settings) outright', async () => {
    await setSetting('kept', 'old');
    const before = await snapshot();
    const { undo } = await undoable(async () => {
      await setSetting('kept', 'new');
      await setSetting('added', 'x');
      await db.settings.delete('activeProgramId');
    });
    await undo();
    expect(await snapshot()).toEqual(before);
    expect(await getSetting('added')).toBeUndefined();
  });

  it('covers account records written outside `tx`', async () => {
    const id = await saveTimer('tabata', { kind: 'tabata', work: 20, rest: 10, rounds: 8 } as never);
    const before = await snapshot();
    const { undo } = await undoable(() => deleteTimer(id));
    await undo();
    expect(await snapshot()).toEqual(before);
  });

  it('records nothing that only reads or writes a row back unchanged', async () => {
    const p = await active();
    const { undo } = await undoable(async () => {
      await db.programs.put({ ...(await db.programs.get(p.program.id))! });
    });
    expect(await countWrites(undo)).toBe(0);
  });

  it('costs writes in proportion to the rows changed, not the database', async () => {
    const p = await active();
    const plan = p.plans[0]!;
    await logSet(plan.id, { weight: 65, reps: 12 });
    let changed = 0;
    const { undo } = await undoable(async () => {
      changed = await countWrites(() => deleteProgram(p.program.id));
    });
    expect(changed).toBe(1);
    expect(await db.setPlans.count()).toBeGreaterThan(50);
    expect(await countWrites(undo)).toBe(1);
  });

  it('undoes once', async () => {
    const p = await active();
    const { undo } = await undoable(() => deleteProgram(p.program.id));
    await undo();
    await deleteProgram(p.program.id);
    await undo();
    expect((await db.programs.get(p.program.id))?.deletedAt).toBeDefined();
  });

  it('undoes nothing if the action throws', async () => {
    const p = await active();
    const before = await snapshot();
    await expect(
      undoable(async () => {
        await deleteProgram(p.program.id);
        throw new Error('boom');
      }),
    ).rejects.toThrow('boom');
    expect(await snapshot()).toEqual(before);
  });

  it('works inside a transaction the caller opened', async () => {
    const p = await active();
    const before = await snapshot();
    const { undo } = await tx(() => undoable(() => deleteProgram(p.program.id)));
    await undo();
    expect(await snapshot()).toEqual(before);
  });
});
