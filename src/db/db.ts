import Dexie, { type EntityTable, type Table, type Transaction } from 'dexie';
import { ALL_KINDS, RECORD_KINDS, programOf, type Kind, type RecordKind, type RowOf } from '../domain/kinds';
import { ONE_OFFS_ID } from '../domain/oneOff';
import type { BaseRecord, Setting } from '../domain/types';

// The kinds live in domain/kinds.ts: one synced table here per kind.
export { ACCOUNT_KINDS, RECORD_KINDS, type AccountKind, type RecordKind } from '../domain/kinds';

/** Every table: one per record kind, plus local settings and a first load's staged rows (Staged). */
export const TABLES = [...ALL_KINDS, 'settings', 'staged'] as const;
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
 * means loaded. A phone that held its space before this existed is checked once (the v10
 * upgrade): its pull may have been cut off, and nothing would show it.
 */
export const SPACE_LOADING = 'sync.loading';

/**
 * A first load under way (SPACE_LOADING, as JSON), of `space`; '' while signed in with the space
 * to show not known yet (spaceLifecycle's enter settles it).
 *
 * `local`: the programs on this phone when it started (made before signing in, restored from a
 * backup, or held from before the upgrade). They stay usable while the rest comes, so what comes
 * is kept aside (Staged) and merged into the space all at once when the last page is in, by the
 * usual rules, then settled (regenerated) in the same transaction: until then nothing of it
 * shows, and nothing here is built on part of it. Without `local` the phone has nothing of the
 * space's to show, screens say it's loading, and nothing can write it: pages go straight into
 * its tables, and the settling ends it as above.
 *
 * `made`: programs made here meanwhile. `arrived`: programs that rows have been staged for; a
 * program can't be made with one of their ids. `generated`: set plans regenerated here meanwhile.
 * They're derived, not chosen: at the merge, the server's copy of one wins (a goal set by hand
 * elsewhere), and the settling regenerates it again.
 */
export interface Loading {
  space: string;
  local?: string[];
  made?: string[];
  arrived?: string[];
  generated?: string[];
}

const strings = (v: unknown) => (Array.isArray(v) ? v.map(String) : undefined);
const LISTS = ['local', 'made', 'arrived', 'generated'] as const;

function parseLoading(raw: string | undefined): Loading | undefined {
  if (raw === undefined) return undefined;
  try {
    const v = JSON.parse(raw) as Record<string, unknown>;
    const out: Loading = { space: String(v.space ?? '') };
    for (const k of LISTS) {
      const list = strings(v[k]);
      if (list) out[k] = list;
    }
    return out;
  } catch {
    return { space: raw };
  }
}

/** Whether `programId` can change while `loading`: one of the phone's own. */
export const isUsable = (loading: Loading, programId: string | undefined) =>
  programId !== undefined && (!!loading.local?.includes(programId) || !!loading.made?.includes(programId));

/** Whether a first load keeps its pages aside (see Loading). */
export const stagesPages = (loading: Loading) => loading.local !== undefined;

/** A first load's row from the server, kept aside until it's all in (see Loading). */
export interface Staged {
  kind: RecordKind;
  id: string;
  rev: number;
  updated_at: number;
  data: BaseRecord;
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
  staged!: Table<Staged, [string, string]>;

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
    // v10: a first load's rows, kept aside until it's all in (see Loading). A space held from
    // before may be one whose pull was cut off, with nothing to show it: it's pulled again from
    // the start, as a first load with everything here its own (dirty records stay, and goals
    // regenerated meanwhile give way to the server's).
    this.version(10)
      .stores({ staged: '[kind+id]' })
      .upgrade(async (t) => {
        const settings = t.table<Setting, string>('settings');
        const shown = (await settings.get(SHOWN_SPACE))?.value;
        let space: unknown;
        try {
          space = shown ? (JSON.parse(shown) as { id?: unknown }).id : undefined;
        } catch {
          space = undefined;
        }
        if (typeof space !== 'string' || (await settings.get(`sync.cursor:${space}`)) === undefined) return;
        const local = (await t.table('programs').toCollection().primaryKeys()).map(String);
        await settings.delete(`sync.cursor:${space}`);
        await settings.put({ key: SPACE_LOADING, value: JSON.stringify({ space, ...(local.length ? { local } : {}) } satisfies Loading) });
      });

    // Before anything else reads or writes: whether the shown space is still loading.
    this.on('ready', () => this.readLoading(), true);

    // While the shown space loads, its records change only by sync (syncWrite, asSyncRun) or in
    // the phone's own programs (Loading.local, .made); with none of those, nothing else writes.
    // With some, nothing of what's coming is in the tables yet (it's staged), so a write here can
    // only reach it by id: a write to a staged record or to a program on its way, or one moving a
    // record out of a program, is refused. The setting and the staged rows are read in the
    // write's own transaction, so another tab, or a load that starts while the write waits its
    // turn, can't slip past it.
    this.use({
      stack: 'dbcore',
      name: 'spaceLoadingGuard',
      create: (down) => {
        const loadingIn = new WeakMap<object, Promise<Loading | undefined>>();
        // Looked up when used: a database from before v10 opens (and upgrades) without `staged`.
        const hasStaged = () => down.schema.tables.some((t) => t.name === 'staged');
        return {
          ...down,
          transaction(stores, mode, options) {
            // Writes to space records also read the setting and the staged rows: their transaction must cover them.
            if (mode === 'readwrite' && stores.some((t) => SPACE_TABLES.has(t))) stores = [...new Set([...stores, 'settings', ...(hasStaged() ? ['staged'] : [])])];
            return down.transaction(stores, mode, options);
          },
          table(name) {
            const table = down.table(name);
            if (!SPACE_TABLES.has(name)) return table;
            const kind = name as RecordKind;
            return {
              ...table,
              async mutate(req) {
                if (loaders.has(req.trans)) return table.mutate(req);
                const settings = down.table('settings');
                let read = loadingIn.get(req.trans);
                if (!read) loadingIn.set(req.trans, (read = settings.get({ trans: req.trans, key: SPACE_LOADING }).then((s: Setting | undefined) => parseLoading(s?.value))));
                const loading = await read;
                if (!loading) return table.mutate(req);
                if (req.type !== 'add' && req.type !== 'put') throw new SpaceLoadingError();
                const values = req.values as BaseRecord[];
                const [old, incoming] = (await Promise.all([
                  table.getMany({ trans: req.trans, keys: values.map((v) => v.id) }),
                  hasStaged() ? down.table('staged').getMany({ trans: req.trans, keys: values.map((v) => [kind, v.id]) }) : values.map(() => undefined),
                ])) as [(BaseRecord | undefined)[], (Staged | undefined)[]];
                // A program made now, with an id nothing is on its way for (not while nothing of
                // the space shows to make one in). The one-off workouts' program has a fixed id:
                // the space may have its own, and the two merge like any record.
                const fresh = values.map(
                  (v, i) => kind === 'programs' && req.type === 'add' && stagesPages(loading) && old[i] === undefined && (v.id === ONE_OFFS_ID || !loading.arrived?.includes(v.id)),
                );
                const allowed = values.every((v, i) => {
                  if (fresh[i]) return true;
                  const p = programOf(kind, v);
                  if (!isUsable(loading, p)) return false;
                  // Moving a record from one program to another.
                  if (old[i] !== undefined && programOf(kind, old[i]!) !== p) return false;
                  // A staged record of another program, reached by its id.
                  const s = incoming[i];
                  return s === undefined || programOf(kind, s.data) === p;
                });
                if (!allowed) throw new SpaceLoadingError();
                const res = await table.mutate(req);
                // Made once it's in: rows of it may follow in this transaction.
                const made = values.filter((_v, i) => fresh[i] && !res.failures[i]).map((v) => v.id);
                if (made.length) {
                  loading.made = [...new Set([...(loading.made ?? []), ...made])];
                  await settings.mutate({ type: 'put', trans: req.trans, values: [{ key: SPACE_LOADING, value: JSON.stringify(loading) }] });
                }
                return res;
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
    return this.shownLoading !== undefined && this.shownLoading.local === undefined;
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

  /** The shown space `space` is being pulled from nothing; `local`: the programs already here, if any (see Loading). */
  async startLoading(space: string, local?: string[]): Promise<void> {
    if (!local) this.holdLoading(space);
    try {
      await this.syncWrite(() => this.settings.put({ key: SPACE_LOADING, value: JSON.stringify({ space, ...(local ? { local } : {}) } satisfies Loading) }));
    } finally {
      await this.readLoading();
    }
  }

  /**
   * The space to show is now known: a load started while it wasn't ('') becomes its, keeping
   * what it had (as does one already its, if the app closed right after settling it). Returns
   * false if there was none.
   */
  async settleLoading(space: string): Promise<boolean> {
    const loading = await this.loadingNow();
    if (loading === undefined || (loading.space !== '' && loading.space !== space)) return false;
    if (loading.space === space) return true;
    await this.syncWrite(() => this.settings.put({ key: SPACE_LOADING, value: JSON.stringify({ ...loading, space } satisfies Loading) }));
    await this.readLoading();
    return true;
  }

  /** Keeps a first load's page aside (see Loading). Call inside syncWrite. */
  async stage(rows: readonly Staged[]): Promise<void> {
    await this.staged.bulkPut(rows.map(({ kind, id, rev, updated_at, data }) => ({ kind, id, rev, updated_at, data })));
    const loading = await this.loadingNow();
    if (!loading) return;
    const arrived = new Set(loading.arrived);
    const before = arrived.size;
    for (const r of rows) {
      const p = programOf(r.kind, r.data);
      if (p !== undefined) arrived.add(p);
    }
    if (arrived.size !== before) await this.settings.put({ key: SPACE_LOADING, value: JSON.stringify({ ...loading, arrived: [...arrived] } satisfies Loading) });
  }

  /**
   * Set plans `ids` were just regenerated here: while a first load is under way, they're noted
   * as derived (Loading.generated). Call in the regenerating transaction. Dexie's own promise:
   * it's awaited inside transactions.
   */
  noteGenerated(ids: readonly string[]): Promise<void> {
    const t = Dexie.currentTransaction;
    if (!ids.length || (t && loaders.has(t.idbtrans))) return Dexie.Promise.resolve();
    return this.settings.get(SPACE_LOADING).then(async (s) => {
      const loading = parseLoading(s?.value);
      if (!loading) return;
      const generated = new Set(loading.generated);
      const before = generated.size;
      for (const id of ids) generated.add(id);
      if (generated.size !== before) await this.settings.put({ key: SPACE_LOADING, value: JSON.stringify({ ...loading, generated: [...generated] } satisfies Loading) });
    });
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
