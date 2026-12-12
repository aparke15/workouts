import Dexie, { type EntityTable, type Table, type Transaction } from 'dexie';
import { ALL_KINDS, RECORD_KINDS, type Kind, type RowOf } from '../domain/kinds';
import type { BaseRecord, Setting } from '../domain/types';

// The kinds live in domain/kinds.ts: one synced table here per kind.
export { ACCOUNT_KINDS, RECORD_KINDS, type AccountKind, type RecordKind } from '../domain/kinds';

/** Every table: one per record kind, plus local settings. */
export const TABLES = [...ALL_KINDS, 'settings'] as const;
export type TableName = (typeof TABLES)[number];

/**
 * Local-only bookkeeping on synced records: `dirty: 1` means "changed here, not yet pushed".
 * Set automatically on every local write; cleared only by sync.
 */
export interface SyncMark {
  dirty?: 1;
}

// Transactions opened by sync to apply remote rows or clear dirty marks; writes in them stay clean.
const syncTransactions = new WeakSet<Transaction>();
// Transactions of the sync run's own follow-up (see asSyncRun): they may write a loading space.
const runTransactions = new WeakSet<Transaction>();

/** Whether `t`, or a transaction it's nested in, is in `set`. */
function within(set: WeakSet<Transaction>, t: Transaction | null): boolean {
  for (let x: (Transaction & { parent?: Transaction }) | null = t; x; x = x.parent ?? null) if (set.has(x)) return true;
  return false;
}

/**
 * Set while the shown space's first pull hasn't finished: its value is that space's id. Goes with
 * the space (sync/spaceLifecycle.ts SETTINGS.space), so closing the app halfway leaves it set. No
 * setting means loaded, which is how a phone from before it holds its space.
 */
export const SPACE_LOADING = 'sync.loading';

/** A write to the space records, or a copy of them, while the shown space is still loading (see SPACE_LOADING). */
export class SpaceLoadingError extends Error {
  constructor(message = "this space is still loading. try again once it's all here.") {
    super(message);
    this.name = 'SpaceLoadingError';
  }
}

type KindTables = { [K in Kind]: EntityTable<RowOf<K>, 'id'> };
export interface LiftDB extends KindTables {}

export class LiftDB extends Dexie {
  settings!: EntityTable<Setting, 'key'>;

  /**
   * SPACE_LOADING as the write guard sees it. Dexie's hooks can't read the database, so it's
   * kept here: read when the database opens and after anything that may change it (readLoading),
   * and set ahead of the setting when a load starts, so no write slips in between.
   */
  private spaceLoading = false;
  private loadingListeners = new Set<() => void>();

  private setLoading(on: boolean): void {
    if (on === this.spaceLoading) return;
    this.spaceLoading = on;
    for (const l of this.loadingListeners) l();
  }

  constructor(name = 'liftlog') {
    super(name);
    this.version(1).stores({
      programs: 'id, updatedAt',
      days: 'id, programId, updatedAt',
      exercises: 'id, programId, dayId, updatedAt',
      setPlans: 'id, programId, exerciseId, [exerciseId+week], updatedAt',
      setLogs: 'id, programId, exerciseId, setPlanId, updatedAt',
      settings: 'key',
    });
    // v2: sync. Everything written before sync existed still needs pushing.
    this.version(2)
      .stores({
        programs: 'id, updatedAt, dirty',
        days: 'id, programId, updatedAt, dirty',
        exercises: 'id, programId, dayId, updatedAt, dirty',
        setPlans: 'id, programId, exerciseId, [exerciseId+week], updatedAt, dirty',
        setLogs: 'id, programId, exerciseId, setPlanId, updatedAt, dirty',
      })
      .upgrade(async (t) => {
        for (const k of ['programs', 'days', 'exercises', 'setPlans', 'setLogs']) await t.table<BaseRecord & SyncMark>(k).toCollection().modify({ dirty: 1 });
      });
    // v3: finished workouts (for the workout timer and the calendar).
    this.version(3).stores({ workouts: 'id, programId, endedAt, updatedAt, dirty' });
    // v4: program states (active, up next, inactive, ended), synced so every phone and the trainer agree.
    this.version(4).stores({ programStates: 'id, programId, status, updatedAt, dirty' });
    // v5: the account's own records (body weight, settings), synced apart from any space.
    this.version(5).stores({ bodyEntries: 'id, date, updatedAt, dirty', accountSettings: 'id, updatedAt, dirty' });
    // v6: timers saved to the account (tabata, EMOM, AMRAP, HIIT).
    this.version(6).stores({ timers: 'id, updatedAt, dirty' });
    // v7: notes written about an exercise during a workout.
    this.version(7).stores({ exerciseNotes: 'id, programId, exerciseId, updatedAt, dirty' });
    // v8: weekly check-ins (the account's own; shared with a trainer only if the client says so).
    this.version(8).stores({ checkIns: 'id, weekStart, updatedAt, dirty' });
    // v9: a trainer's replies to their clients' workout notes.
    this.version(9).stores({ noteReplies: 'id, programId, exerciseId, updatedAt, dirty' });

    // Before anything else reads or writes: whether the shown space is still loading.
    this.on('ready', () => this.readLoading(), true);

    // A kind without a table here fails right away, at this.table().
    for (const k of ALL_KINDS) {
      const table = this.table<BaseRecord & SyncMark, string>(k);
      // Space records can't change while the shown space loads: an edit then works from part of
      // a program and overwrites what hasn't arrived yet (a goal set by hand, say). Only sync's
      // own writes and its follow-up (asSyncRun) may. Account records belong to no space. Edits
      // delete by marking (deletedAt), which is an update; only sync and the space lifecycle
      // remove rows, so there's no 'deleting' hook (it would make clearing a space read every row).
      const guarded = (RECORD_KINDS as readonly string[]).includes(k);
      const guard = (trans: Transaction) => {
        if (guarded && this.spaceLoading && !within(syncTransactions, trans) && !within(runTransactions, trans)) throw new SpaceLoadingError();
      };
      table.hook('creating', (_key, obj, trans) => {
        guard(trans);
        if (!syncTransactions.has(trans)) obj.dirty = 1;
      });
      table.hook('updating', (_mods, _key, _obj, trans) => {
        guard(trans);
        return syncTransactions.has(trans) ? undefined : { dirty: 1 };
      });
    }
  }

  /** Whether the shown space's first pull is still going (SPACE_LOADING): its records can't be edited until it's done. */
  get loadingSpace(): boolean {
    return this.spaceLoading;
  }

  /**
   * Calls `l` whenever loadingSpace changes; returns a function that stops it. Screens follow
   * this rather than the setting itself: it changes before the records are cleared and after
   * they've all arrived, so a half-loaded space never shows.
   */
  onLoadingChange(l: () => void): () => void {
    this.loadingListeners.add(l);
    return () => this.loadingListeners.delete(l);
  }

  /** Reads SPACE_LOADING again for the write guard. Call after anything that may have changed it. */
  async readLoading(): Promise<void> {
    this.setLoading((await this.settings.get(SPACE_LOADING)) !== undefined);
  }

  /**
   * Locks the space records now, ahead of a write that sets SPACE_LOADING, until the next
   * readLoading. Call it before that write's transaction, so nothing gets in before it.
   */
  holdLoading(): void {
    this.setLoading(true);
  }

  /** The shown space `space` is being pulled from nothing: its records can't be edited until finishLoading. */
  async startLoading(space: string): Promise<void> {
    this.holdLoading();
    try {
      await this.syncWrite(() => this.settings.put({ key: SPACE_LOADING, value: space }));
    } finally {
      await this.readLoading();
    }
  }

  /** The shown space has fully loaded: its first pull and the sync run's follow-up to it are done. */
  async finishLoading(): Promise<void> {
    await this.syncWrite(() => this.settings.delete(SPACE_LOADING));
    await this.readLoading();
  }

  /**
   * Runs `fn` in one transaction that may write the space records even while the shown space
   * loads: the sync run's own follow-up to a pull (regenerating the programs it changed). Unlike
   * syncWrite, its writes are marked as changed here and go up like any edit.
   */
  asSyncRun<T>(fn: () => Promise<T>): Promise<T> {
    return this.transaction('rw', [...TABLES], async () => {
      const t = Dexie.currentTransaction;
      if (t) runTransactions.add(t);
      return fn();
    });
  }

  recordTable(kind: Kind): Table<BaseRecord & SyncMark, string> {
    return this.table<BaseRecord & SyncMark, string>(kind);
  }

  /** Runs `fn` in a transaction whose writes are not marked dirty (sync applying remote data). */
  syncWrite<T>(fn: () => Promise<T>): Promise<T> {
    return this.transaction('rw', [...TABLES], async () => {
      const t = Dexie.currentTransaction;
      if (t) syncTransactions.add(t);
      return fn();
    });
  }
}

export const db = new LiftDB();

/** A record without local sync bookkeeping (for export and upload). */
export function withoutSyncMark<T extends object>(row: T & SyncMark): T {
  const { dirty: _dirty, ...rest } = row;
  return rest as T;
}

export const newId = (): string => crypto.randomUUID();
export const now = (): number => Date.now();

export async function getSetting(key: string, d: LiftDB = db): Promise<string | undefined> {
  return (await d.settings.get(key))?.value;
}

export async function setSetting(key: string, value: string, d: LiftDB = db): Promise<void> {
  await d.settings.put({ key, value });
}

export const ACTIVE_PROGRAM = 'activeProgramId';

/** The space this phone shows (a SpaceInfo as JSON). Kept by the space lifecycle (sync/spaceLifecycle.ts). */
export const SHOWN_SPACE = 'sync.space';

/** The id of the space this phone shows, if any. */
export async function shownSpaceId(d: LiftDB = db): Promise<string | undefined> {
  const raw = await getSetting(SHOWN_SPACE, d);
  if (!raw) return undefined;
  try {
    const id = (JSON.parse(raw) as { id?: unknown }).id;
    return typeof id === 'string' ? id : undefined;
  } catch {
    return undefined;
  }
}
