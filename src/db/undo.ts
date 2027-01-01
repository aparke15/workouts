import Dexie, { type Table, type Transaction } from 'dexie';
import { RESTORED_GOAL, ACCOUNT_KINDS, RECORD_KINDS, SPACE_LOADING, SpaceChanged, db, now, spaceIdentity, type LiftDB } from './db';
import { tx } from './repo';
import { chosenAt, sameGoal } from '../domain/goalMerge';
import type { SetPlan } from '../domain/types';

type Row = { [k: string]: unknown };

/** Undoes an action. Safe to call more than once: only the first call does anything. */
export type Undo = () => Promise<void>;

export interface Undoable<T> {
  /** What the action returned. */
  value: T;
  undo: Undo;
}

/** Synced tables get soft deletes and a fresh `updatedAt` on undo; the rest (`settings`) are local. */
const SYNCED = new Set<string>([...RECORD_KINDS, ...ACCOUNT_KINDS]);

/** One table's rows touched by an action, keyed by primary key, with each row as it was before. */
type Touched = Map<string, Row | undefined>;
/** Every table touched by an action. */
type Recording = Map<string, Touched>;

// Recordings in progress, by the IndexedDB transaction the action runs in.
// Nested `tx()` calls share their parent's IDBTransaction, so the action's writes all land in one.
const recordings = new WeakMap<IDBTransaction, Recording>();
const hooked = new WeakSet<LiftDB>();

/**
 * Sync's own state, written alongside an action but not part of it: whether the shown space is
 * still loading (SPACE_LOADING, which may note a program made by the action) and a first load's
 * staged rows. Putting it back would undo a load, or start one again.
 */
const notRecorded = (table: string, key: unknown) => table === 'staged' || (table === 'settings' && String(key) === SPACE_LOADING);

/** Notes a row's state before its first write in a recorded transaction; later writes keep the first. */
function note(table: string, key: unknown, before: Row | undefined, trans: Transaction): void {
  const rec = recordings.get(trans.idbtrans);
  if (!rec || notRecorded(table, key)) return;
  let touched = rec.get(table);
  if (!touched) rec.set(table, (touched = new Map()));
  const k = String(key);
  if (!touched.has(k)) touched.set(k, before === undefined ? undefined : structuredClone(before));
}

/**
 * Hooks every table's writes, the same way `db.ts` marks writes dirty. Tables come from the
 * schema, so a new table is covered without being listed here. Outside a recording a hook costs
 * one WeakMap lookup.
 */
function hookWrites(d: LiftDB): void {
  if (hooked.has(d)) return;
  hooked.add(d);
  for (const table of d.tables as Table<Row, unknown>[]) {
    const name = table.name;
    const pk = table.schema.primKey.keyPath as string;
    table.hook('creating', (key, obj, trans) => note(name, key ?? obj[pk], undefined, trans));
    table.hook('updating', (_mods, key, obj, trans) => note(name, key, obj, trans));
    table.hook('deleting', (key, obj, trans) => note(name, key, obj, trans));
  }
}

/** Sync bookkeeping that is not part of what the action changed. */
const withoutDirty = (r: Row): Row => {
  const { dirty: _dirty, ...rest } = r;
  return rest;
};
const same = (a: Row | undefined, b: Row | undefined): boolean =>
  a === undefined || b === undefined ? a === b : JSON.stringify(withoutDirty(a)) === JSON.stringify(withoutDirty(b));

/** Putting a set plan back is a choice of goal when that changes it. Otherwise the last choice keeps its time. */
function goalTimeAfterUndo(prev: Row, current: Row | undefined, t: number): number | undefined {
  const [was, is] = [prev as unknown as SetPlan, current as unknown as SetPlan | undefined];
  return sameGoal(was, is) ? is?.overrideAt : chosenAt(t, was, is);
}

/**
 * Runs `action` in one transaction and records the rows it writes, so they can be put back.
 * Covers database changes only: run side effects (timers, navigation, toasts) outside `action`.
 *
 * Undo reverts only the rows the action changed, so anything logged in the meantime survives.
 * Synced records are reverted as new edits (fresh `updatedAt`, soft deletes) so the undo reaches
 * other devices instead of losing to the action under last-write-wins. Putting back a goal set by
 * hand is a new choice for the same reason (docs/adr/0012), unless nothing here has gone up yet:
 * then nobody else has seen the goal it undoes, and the earlier one keeps its time.
 * Cost is in the rows the action wrote, not in the size of the database.
 */
export async function undoable<T>(action: () => Promise<T>): Promise<Undoable<T>> {
  hookWrites(db);
  // Per table: each changed row's key and its state before the action (undefined: it was created).
  const changes = new Map<string, Map<string, Row | undefined>>();
  const writtenPlans = new Map<string, Row | undefined>();
  const writtenLogs = new Map<string, Row | undefined>();
  // An undo can outlive the space where it was recorded, even while its toast is visible.
  let destination: string;
  let requiresStaging = false;
  const value = await tx(async () => {
    const trans = Dexie.currentTransaction;
    if (!trans) throw new Error('undoable: no transaction');
    const rec: Recording = new Map();
    // An undoable nested in another one records into the outer one, which undoes it all.
    const outer = recordings.get(trans.idbtrans);
    if (!outer) recordings.set(trans.idbtrans, rec);
    try {
      const v = await action();
      if (outer) return v;
      // Keep only rows whose content changed (written back unchanged, or created then deleted).
      for (const [name, touched] of rec) {
        const keys = [...touched.keys()];
        const after = (await db.table(name).bulkGet(keys)) as (Row | undefined)[];
        const before = new Map<string, Row | undefined>();
        keys.forEach((k, i) => {
          const b = touched.get(k);
          if (!same(b, after[i])) {
            before.set(k, b);
            if (name === 'setPlans') writtenPlans.set(k, after[i]);
            if (name === 'setLogs') writtenLogs.set(k, after[i]);
          }
        });
        if (before.size) changes.set(name, before);
      }
      destination = (await spaceIdentity()).token;
      if ([...changes.get('settings')?.keys() ?? []].some(key => key.startsWith(RESTORED_GOAL))) {
        requiresStaging = !!(await db.loadingNow());
      }
      return v;
    } finally {
      if (!outer) recordings.delete(trans.idbtrans);
    }
  });

  let done = false;
  const undo: Undo = async () => {
    if (done || !changes.size) return;
    done = true;
    await tx(async () => {
      const space = await spaceIdentity();
      if (space.token !== destination) throw new SpaceChanged();
      const mayHaveGoneUp = space.id !== undefined && !(await db.loadingNow());
      // A first-load merge can replace a generated plan while Undo is visible.
      // Replaying the saved plan would publish the old override with a fresh timestamp.
      if (requiresStaging && !(await db.loadingNow())) {
        throw new Error('goals changed during sync. review them before editing.');
      }
      // A restored log can be edited before the restore toast expires.
      // Check every affected row before reverting any part of the action.
      for (const [table, written, label] of [
        ['setLogs', writtenLogs, 'training'], ['setPlans', writtenPlans, 'goals'],
      ] as const) {
        if (!written.size) continue;
        const ids = [...written.keys()];
        const current = await db.table<Row, string>(table).bulkGet(ids);
        if (ids.some((id, i) => !same(written.get(id), current[i]))) {
          throw new Error(`${label} changed since this action. review the latest records before editing.`);
        }
      }
      const t = now();
      for (const [name, before] of changes) {
        const table = db.table(name);
        const synced = SYNCED.has(name);
        for (const [k, prev] of before) {
          if (prev === undefined) {
            if (synced) await table.update(k, { deletedAt: t, updatedAt: t });
            else await table.delete(k);
          } else {
            const restored = withoutDirty(prev);
            if (name === 'setPlans' && mayHaveGoneUp) restored['overrideAt'] = goalTimeAfterUndo(prev, (await table.get(k)) as Row | undefined, t);
            await table.put(synced ? { ...restored, updatedAt: t } : restored);
          }
        }
      }
    });
  };
  return { value, undo };
}
