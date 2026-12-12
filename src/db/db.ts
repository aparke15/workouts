import Dexie, { type EntityTable, type Table, type Transaction } from 'dexie';
import { ALL_KINDS, RECORD_KINDS, programOf, type Kind, type RecordKind, type RowOf } from '../domain/kinds';
import { ONE_OFFS_ID } from '../domain/oneOff';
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
// The IndexedDB transactions that may write a loading space: sync's own (syncWrite) and the sync
// run's follow-up (asSyncRun). Nested transactions share their parent's, so they're covered too.
const loaders = new WeakSet<object>();

/**
 * Set while the shown space's first load hasn't finished (see Loading). Goes with the space
 * (sync/spaceLifecycle.ts SETTINGS.space), so closing the app halfway leaves it set. No setting
 * means loaded, which is how a phone from before it holds its space.
 */
export const SPACE_LOADING = 'sync.loading';

/**
 * A first load under way (SPACE_LOADING, as JSON). Nothing of the space can change until it's
 * done, but with `open`: the programs listed there, which were already whole on this phone before
 * it started (made here before signing in) or were made here during it. Then the space shows as
 * it comes; without `open`, screens say it's loading instead.
 */
export interface Loading {
  space: string;
  open?: string[];
}

function parseLoading(raw: string | undefined): Loading | undefined {
  if (raw === undefined) return undefined;
  try {
    const v = JSON.parse(raw) as Partial<Loading>;
    return { space: String(v.space ?? ''), ...(Array.isArray(v.open) ? { open: v.open.map(String) } : {}) };
  } catch {
    return { space: raw };
  }
}

/** Whether a write of these rows of `kind` may go through while `loading`; a new program joins `open`. */
function mayWrite(loading: Loading, kind: string, type: string, values: BaseRecord[] | undefined): boolean {
  const open = loading.open;
  if (!open || !values) return false;
  return values.every((v) => {
    const p = programOf(kind as RecordKind, v);
    if (p !== undefined && open.includes(p)) return true;
    // A program made here now, with a fresh id, can't be partly pulled. (The one-off workouts'
    // program has a fixed id: the space may already hold its own.)
    if (kind === 'programs' && type === 'add' && v.id !== ONE_OFFS_ID) {
      open.push(v.id);
      return true;
    }
    return false;
  });
}

/** A write to the space records, or a copy of them, while the shown space is still loading (see SPACE_LOADING). */
export class SpaceLoadingError extends Error {
  constructor(message = "this space is still loading. try again once it's all here.") {
    super(message);
    this.name = 'SpaceLoadingError';
  }
}

const SPACE_TABLES = new Set<string>(RECORD_KINDS);

type KindTables = { [K in Kind]: EntityTable<RowOf<K>, 'id'> };
export interface LiftDB extends KindTables {}

export class LiftDB extends Dexie {
  settings!: EntityTable<Setting, 'key'>;

  /**
   * SPACE_LOADING as screens see it, kept here so they can follow it without a query. Read when
   * the database opens and after anything that may change it (readLoading), and set ahead of
   * the setting when a switch starts (holdLoading), so a space being cleared never shows. Writes
   * don't go by it: the guard reads the setting itself, in their own transaction.
   */
  private shownLoading: Loading | undefined;
  private loadingListeners = new Set<() => void>();

  private setLoading(next: Loading | undefined): void {
    if (JSON.stringify(next) === JSON.stringify(this.shownLoading)) return;
    this.shownLoading = next;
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

    // Space records can't change while the shown space loads: an edit then works from part of a
    // program and overwrites what hasn't arrived yet (a goal set by hand, say). Only sync's own
    // writes and its follow-up (asSyncRun) may, and edits to programs that were already whole
    // here (Loading.open). The setting is read in the write's own transaction, so another tab,
    // or a load that starts while the write waits its turn, can't slip past it.
    this.use({
      stack: 'dbcore',
      name: 'spaceLoadingGuard',
      create: (down) => {
        const loadingIn = new WeakMap<object, Promise<Loading | undefined>>();
        const settings = down.table('settings');
        return {
          ...down,
          transaction(stores, mode, options) {
            // Writes to space records also read the setting: their transaction must cover it.
            if (mode === 'readwrite' && !stores.includes('settings') && stores.some((t) => SPACE_TABLES.has(t))) stores = [...stores, 'settings'];
            return down.transaction(stores, mode, options);
          },
          table(name) {
            const table = down.table(name);
            if (!SPACE_TABLES.has(name)) return table;
            return {
              ...table,
              async mutate(req) {
                if (!loaders.has(req.trans)) {
                  let read = loadingIn.get(req.trans);
                  if (!read) loadingIn.set(req.trans, (read = settings.get({ trans: req.trans, key: SPACE_LOADING }).then((s: Setting | undefined) => parseLoading(s?.value))));
                  const loading = await read;
                  if (loading) {
                    const before = loading.open?.length;
                    const values = req.type === 'add' || req.type === 'put' ? (req.values as BaseRecord[]) : undefined;
                    if (!mayWrite(loading, name, req.type, values)) throw new SpaceLoadingError();
                    if (loading.open?.length !== before) await settings.mutate({ type: 'put', trans: req.trans, values: [{ key: SPACE_LOADING, value: JSON.stringify(loading) }] });
                  }
                }
                return table.mutate(req);
              },
            };
          },
        };
      },
    });

    // A kind without a table here fails right away, at this.table().
    for (const k of ALL_KINDS) {
      const table = this.table<BaseRecord & SyncMark, string>(k);
      table.hook('creating', (_key, obj, trans) => {
        if (!syncTransactions.has(trans)) obj.dirty = 1;
      });
      table.hook('updating', (_mods, _key, _obj, trans) => (syncTransactions.has(trans) ? undefined : { dirty: 1 }));
    }
  }

  /**
   * The first load under way, as screens see it (see shownLoading): it can lag another tab's
   * by a moment. To decide whether something can be read or written, use loadingNow.
   */
  get loading(): Loading | undefined {
    return this.shownLoading;
  }

  /** Whether the shown space is loading with nothing of it usable yet: screens show that instead of it. */
  get loadingSpace(): boolean {
    return this.shownLoading !== undefined && this.shownLoading.open === undefined;
  }

  /** The first load under way, read from the database (in the current transaction, if any). */
  async loadingNow(): Promise<Loading | undefined> {
    return parseLoading((await this.settings.get(SPACE_LOADING))?.value);
  }

  /** Calls `l` whenever `loading` changes; returns a function that stops it. */
  onLoadingChange(l: () => void): () => void {
    this.loadingListeners.add(l);
    return () => this.loadingListeners.delete(l);
  }

  /** Reads SPACE_LOADING again for screens. Call after anything that may have changed it. */
  async readLoading(): Promise<void> {
    this.setLoading(await this.loadingNow());
  }

  /** Screens show the space as loading from now, ahead of a write that sets SPACE_LOADING, until the next readLoading. */
  holdLoading(space: string): void {
    this.setLoading({ space });
  }

  /** The shown space `space` is being pulled from nothing, but for the programs in `open`, if any: see Loading. */
  async startLoading(space: string, open?: string[]): Promise<void> {
    if (!open) this.holdLoading(space);
    try {
      await this.syncWrite(() => this.settings.put({ key: SPACE_LOADING, value: JSON.stringify({ space, ...(open ? { open } : {}) } satisfies Loading) }));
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
      if (t) loaders.add(t.idbtrans);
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
      if (t) {
        syncTransactions.add(t);
        loaders.add(t.idbtrans);
      }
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
