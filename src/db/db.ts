import Dexie, { type EntityTable, type Table, type Transaction } from 'dexie';
import type { AccountSettings, BaseRecord, BodyEntry, Day, Exercise, Program, ProgramState, SavedTimer, SetLog, SetPlan, Setting, Workout } from '../domain/types';

/** Synced tables, by the name used for them in the cloud (`records.kind`). */
export const RECORD_KINDS = ['programs', 'days', 'exercises', 'setPlans', 'setLogs', 'workouts', 'programStates'] as const;
export type RecordKind = (typeof RECORD_KINDS)[number];

/**
 * The account's own records (`account_records.kind` in the cloud): they follow the person, not a
 * space, so switching spaces keeps them. Signing out clears them like everything else.
 */
export const ACCOUNT_KINDS = ['bodyEntries', 'accountSettings', 'timers'] as const;
export type AccountKind = (typeof ACCOUNT_KINDS)[number];

/**
 * Local-only bookkeeping on synced records: `dirty: 1` means "changed here, not yet pushed".
 * Set automatically on every local write; cleared only by sync.
 */
export interface SyncMark {
  dirty?: 1;
}

// Transactions opened by sync to apply remote rows or clear dirty marks; writes in them stay clean.
const syncTransactions = new WeakSet<Transaction>();

export class LiftDB extends Dexie {
  programs!: EntityTable<Program, 'id'>;
  days!: EntityTable<Day, 'id'>;
  exercises!: EntityTable<Exercise, 'id'>;
  setPlans!: EntityTable<SetPlan, 'id'>;
  setLogs!: EntityTable<SetLog, 'id'>;
  workouts!: EntityTable<Workout, 'id'>;
  programStates!: EntityTable<ProgramState, 'id'>;
  bodyEntries!: EntityTable<BodyEntry, 'id'>;
  accountSettings!: EntityTable<AccountSettings, 'id'>;
  timers!: EntityTable<SavedTimer, 'id'>;
  settings!: EntityTable<Setting, 'key'>;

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

    for (const k of [...RECORD_KINDS, ...ACCOUNT_KINDS]) {
      const table = this.table<BaseRecord & SyncMark, string>(k);
      table.hook('creating', (_key, obj, trans) => {
        if (!syncTransactions.has(trans)) obj.dirty = 1;
      });
      table.hook('updating', (_mods, _key, _obj, trans) => (syncTransactions.has(trans) ? undefined : { dirty: 1 }));
    }
  }

  recordTable(kind: RecordKind | AccountKind): Table<BaseRecord & SyncMark, string> {
    return this.table<BaseRecord & SyncMark, string>(kind);
  }

  /** Runs `fn` in a transaction whose writes are not marked dirty (sync applying remote data). */
  syncWrite<T>(fn: () => Promise<T>): Promise<T> {
    return this.transaction('rw', [...RECORD_KINDS, ...ACCOUNT_KINDS, 'settings'], async () => {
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
