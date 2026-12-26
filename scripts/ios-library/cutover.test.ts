import 'fake-indexeddb/auto';
import { readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { afterEach, beforeEach, expect, it } from 'vitest';
import { applyRestore, localLookup, previewRestore } from '../../src/db/backup';
import { db } from '../../src/db/db';
import { buildBackup, describeSkipped, parseBackup, PHONE_SPACE, rowCount, type Backup } from '../../src/domain/backup';
import { exerciseNoteIdFor, planIdFor } from '../../src/domain/ids';
import type {
  AccountSettings, BodyEntry, Day, Exercise, ExerciseNote, Program, ProgramState, SetLog, SetPlan, Workout,
} from '../../src/domain/types';
import { phoneSnapshot } from '../../src/sync/backup';

// Synthetic only. Each case starts in a separate, signed-out IndexedDB.
const at = Date.UTC(2026, 0, 2, 12);
const first = Date.UTC(2025, 0, 6, 12);
const base = (id: string, time = first) => ({ id, createdAt: time, updatedAt: time });
const sizes = [
  { label: 'eight-weeks', completed: 8, days: 3, movements: 5, sets: 3, logs: 360 },
  { label: 'one-year', completed: 52, days: 3, movements: 5, sets: 3, logs: 2340 },
  { label: 'offline-100', completed: 0, days: 1, movements: 10, sets: 10, logs: 0 },
];

function synthetic({ label, completed, days: count, movements, sets }: typeof sizes[number]): Backup {
  const programId = 'rehearsal-' + label;
  const program: Program = {
    ...base(programId), name: 'Rehearsal ' + label, weeks: completed + 1,
    notes: 'Synthetic data for restore testing', isTemplate: false,
  };
  const state: ProgramState = { ...base(programId), programId, status: 'active' };
  const days: Day[] = [];
  const exercises: Exercise[] = [];
  const setPlans: SetPlan[] = [];
  const setLogs: SetLog[] = [];
  const workouts: Workout[] = [];
  const exerciseNotes: ExerciseNote[] = [];
  for (let d = 0; d < count; d++) {
    const dayId = programId + '-d' + d;
    days.push({ ...base(dayId), programId, name: 'Session ' + (d + 1), order: d, type: 'strength' });
    for (let i = 0; i < movements; i++) {
      const exerciseId = dayId + '-e' + i;
      exercises.push({
        ...base(exerciseId), programId, dayId, name: 'Movement ' + (i + 1), order: i,
        metric: 'weight_reps', repRange: '8-10', defaultSets: sets, startWeight: 20,
        progression: { type: 'none', increment: 0, unit: 'kg' }, restSeconds: 0,
        weekSetCounts: {}, activeFromWeek: 1,
      });
      for (let week = 1; week <= program.weeks; week++) {
        const startedAt = first + ((week - 1) * 7 + d * 2) * 86400000;
        if (i === 0 && week <= completed) {
          const endedAt = startedAt + 1800000;
          workouts.push({ ...base(dayId + '-w' + week, endedAt), programId, dayId, week,
            startedAt, endedAt, activeMs: 1800000 });
          exerciseNotes.push({ ...base(exerciseNoteIdFor(exerciseId, week), endedAt),
            programId, exerciseId, week, text: 'Synthetic note ' + week, ...(week === 1 && { deletedAt: endedAt }) });
        }
        for (let setNumber = 1; setNumber <= sets; setNumber++) {
          const id = planIdFor(exerciseId, week, setNumber);
          const manual = completed > 0 && week === program.weeks && i === 0 && setNumber === 1;
          setPlans.push({ ...base(id), programId, exerciseId, week, setNumber, goalWeight: 20, goalReps: 10,
            ...(manual && { override: { weight: 22.5, propagate: false } }) });
          if (week <= completed) {
            const date = startedAt + (i * sets + setNumber) * 60000;
            setLogs.push({ ...base('log-' + id, date), programId, exerciseId, setPlanId: id, week, date,
              actualWeight: 20, actualReps: 10, done: true });
          }
        }
      }
    }
  }
  const settings: AccountSettings = { ...base('settings'), unit: 'kg', countdown: 0 };
  const body: BodyEntry = { ...base('w-2025-01-06'), date: '2025-01-06', unit: 'kg', weight: 72.5 };
  const rows = { programs: [program], programStates: [state], days, exercises, setPlans, setLogs, workouts, exerciseNotes };
  return buildBackup({ source: 'phone', at, spaces: [{ info: PHONE_SPACE, rows }],
    account: { accountSettings: [settings], bodyEntries: [body] } });
}

beforeEach(async () => { await db.open(); });
afterEach(async () => { await db.delete(); });

async function roundTrip(file: Backup) {
  const { backup, skipped } = parseBackup(file, at);
  expect(describeSkipped(skipped)).toBeUndefined();
  const section = backup.spaces[0]!;
  const preview = async () => previewRestore(await localLookup(), section, backup.account);
  expect(await applyRestore(await preview())).toBe(rowCount(section.records) + rowCount(backup.account));
  expect(await applyRestore(await preview())).toBe(0);
  const exported = await phoneSnapshot(db);
  expect({ ...exported, exportedAt: file.exportedAt }).toEqual(file);
}

it.each(sizes)('rehearses a cold restore and repeat for $label', async size => {
  const file = synthetic(size);
  const records = file.spaces[0]!.records;
  expect(records.setLogs).toHaveLength(size.logs);
  expect(records.setPlans).toHaveLength(size.logs + (size.completed ? 45 : 100));
  await roundTrip(file);
  const output = process.env.WORKOUT_CUTOVER_DIR;
  if (output) writeFileSync(join(output, size.label + '.json'), JSON.stringify(file) + '\n', { flag: 'wx' });
}, 60000);

const replay = process.env.WORKOUT_CUTOVER_REPLAY;
if (replay) {
  it.each(sizes)('restores the Swift re-export of $label on the web', async size => {
    const file: Backup = JSON.parse(readFileSync(join(replay, 'swift-' + size.label + '.json'), 'utf8'));
    const initial = synthetic(size);
    if (size.completed) {
      expect(file).toEqual(initial);
    } else {
      const records = file.spaces[0]!.records;
      const plans = initial.spaces[0]!.records.setPlans as SetPlan[];
      const logs = records.setLogs as SetLog[];
      expect(logs.map(l => l.setPlanId).sort()).toEqual(plans.map(p => p.id).sort());
      expect(new Set(logs.map(l => l.id)).size).toBe(100);
      const slots = new Map(plans.map(p => [p.id, p]));
      for (const log of logs) {
        const slot = slots.get(log.setPlanId)!;
        expect(log).toMatchObject({ programId: slot.programId, exerciseId: slot.exerciseId, week: slot.week });
        expect(log.deletedAt).toBeUndefined();
      }
      expect(logs.every(l => l.done && l.actualWeight === 20 && l.actualReps === 10)).toBe(true);
      expect(records.workouts).toHaveLength(1);
      expect(records.workouts![0]).toMatchObject({
        programId: 'rehearsal-offline-100', dayId: 'rehearsal-offline-100-d0', week: 1,
        startedAt: at, endedAt: at + 1_010_000, activeMs: 1_010_000,
      });
      expect(file.account).toEqual(initial.account);
    }
    await roundTrip(file);
  }, 60000);
}
