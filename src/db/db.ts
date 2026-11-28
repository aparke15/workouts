import Dexie, { type EntityTable } from 'dexie';
import type { Day, Exercise, Program, SetLog, SetPlan, Setting } from '../domain/types';

export class LiftDB extends Dexie {
  programs!: EntityTable<Program, 'id'>;
  days!: EntityTable<Day, 'id'>;
  exercises!: EntityTable<Exercise, 'id'>;
  setPlans!: EntityTable<SetPlan, 'id'>;
  setLogs!: EntityTable<SetLog, 'id'>;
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
  }
}

export const db = new LiftDB();

/** Tables holding synced records (everything but local settings). */
export const recordTables = () => [db.programs, db.days, db.exercises, db.setPlans, db.setLogs] as const;

export const newId = (): string => crypto.randomUUID();
export const now = (): number => Date.now();

export async function getSetting(key: string): Promise<string | undefined> {
  return (await db.settings.get(key))?.value;
}

export async function setSetting(key: string, value: string): Promise<void> {
  await db.settings.put({ key, value });
}

export const ACTIVE_PROGRAM = 'activeProgramId';
