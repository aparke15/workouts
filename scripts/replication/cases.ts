import { checkInIdFor, exerciseNoteIdFor, noteReplyIdFor, planIdFor } from '../../src/domain/ids';
import { ALL_KINDS, type Kind, type RowOf } from '../../src/domain/kinds';
import { ONE_OFFS_ID } from '../../src/domain/oneOff';
import type { Input, Write } from './harness';

interface Scenario {
  name: string;
  client?: true;
  steps: (Input & {
    peer?: Write[];
    duringPush?: Write[];
    interruptAfter?: number;
  })[];
}

const start = Date.parse('2025-01-04T23:59:59.980Z');
export const serverTime = start + 100;
const base = (id: string, ms = 10) => ({ id, createdAt: start, updatedAt: start + ms });
const row = <K extends Kind>(kind: K, data: RowOf<K>): Write => ({ kind, data });
const program = (id: string, name: string, ms = 10) =>
  row('programs', { ...base(id, ms), name, weeks: 4, notes: '', isTemplate: false });
const day = (id: string, name: string, programId = 'p', ms = 10) =>
  row('days', { ...base(id, ms), name, programId, order: 0, type: 'strength' });

const slot = { programId: 'p', exerciseId: 'e', week: 1 };
const plan = planIdFor('e', 1, 1);
const sunday = '2025-01-05';
const timer = {
  ...base('timer'), name: 'Intervals',
  timer: { blocks: [{ time: 45, kind: 'work' }, { time: 15, kind: 'rest' }], repeat: 1, restBetween: 0 },
} satisfies RowOf<'timers'>;

// New registry entries require an example. Insert in reverse to expose any
// implementation that pushes in write order instead of registry order.
const samples: { [K in Kind]: RowOf<K> } = {
  programs: { ...base('p'), name: 'Block', weeks: 4, notes: '', isTemplate: false },
  days: { ...base('d'), programId: 'p', name: 'Day', order: 0, type: 'strength' },
  exercises: {
    ...base('e'), programId: 'p', dayId: 'd', name: 'Row', order: 0, metric: 'weight_reps', repRange: '8',
    defaultSets: 1, progression: { type: 'none', increment: 0, unit: 'kg' }, restSeconds: 60, weekSetCounts: {}, activeFromWeek: 1,
  },
  setPlans: { ...base(plan), ...slot, setNumber: 1, goalWeight: 12.5, goalReps: 8 },
  setLogs: { ...base('log'), ...slot, setPlanId: plan, date: start, actualWeight: 12.5, actualReps: 8, done: true },
  exerciseNotes: { ...base(exerciseNoteIdFor('e', 1)), ...slot, text: 'A' },
  noteReplies: { ...base(noteReplyIdFor('e', 1)), ...slot, text: 'B' },
  workouts: { ...base('w', 30), programId: 'p', dayId: 'd', week: 1, startedAt: start, endedAt: start + 30, activeMs: 30 },
  programStates: { ...base('p'), programId: 'p', status: 'active' },
  bodyEntries: { ...base('w-2025-01-04'), date: '2025-01-04', unit: 'kg', weight: 75.25 },
  accountSettings: { ...base('settings'), unit: 'kg' },
  timers: timer,
  checkIns: { ...base(checkInIdFor(sunday), 30), weekStart: sunday, energy: 3 },
};

const reversed = row('timers', { ...timer, timer: { ...timer.timer, blocks: [...timer.timer.blocks].reverse() } });

export const scenarios: Scenario[] = [
  {
    name: 'registry',
    steps: [
      {
        label: 'Push account records and ignore the jsonb echo with reordered timer keys',
        set: 'account',
        writes: [...ALL_KINDS].reverse().map((kind) => ({ kind, data: samples[kind] })),
      },
      { label: 'Push the remaining space records in registry order', set: 'space' },
      { label: 'Resume the account cursor independently', set: 'account' },
    ],
  },
  {
    name: 'space-catch-up',
    steps: [
      {
        label: 'An older app pulls past days',
        set: 'space', omitKind: 'days',
        peer: [program('p', 'Original'), day('d', 'Missed'), program('q', 'Known')],
      },
      {
        label: 'Restart at zero, store the missing day and lose the next page',
        set: 'space', interruptAfter: 2,
        // Clean differences make an accidental overwrite observable even at equal time.
        writes: [{ ...program('p', 'Keep before interruption'), clean: true }, { ...program('q', 'Keep on resume'), clean: true }],
        peer: [program('r', 'After the old cursor', 30)],
      },
      { label: 'Skip known kinds through the old revision and apply later rows', set: 'space' },
      { label: 'Continue from the new cursor', set: 'space' },
    ],
  },
  {
    name: 'account-catch-up',
    steps: [
      {
        label: 'Pull timers without account settings',
        set: 'account', omitKind: 'accountSettings',
        writes: [{ ...reversed, clean: true }],
        peer: [row('accountSettings', samples.accountSettings), row('timers', timer)],
      },
      {
        label: 'Backfill settings and keep a different clean timer',
        set: 'account',
        writes: [{ ...reversed, clean: true }],
      },
      { label: 'A later timer revision is applied', set: 'account', peer: [row('timers', { ...timer, updatedAt: start + 30 })] },
    ],
  },
  {
    name: 'account-clock',
    steps: [
      {
        label: 'Adopt server time for an edit three hours ahead',
        set: 'account', writes: [row('accountSettings', { ...base('settings'), unit: 'kg', updatedAt: serverTime + 3 * 3600_000 })],
      },
      {
        label: 'A peer one millisecond past server time can still win',
        set: 'account', peer: [row('accountSettings', { ...base('settings'), unit: 'lb', updatedAt: serverTime + 1 })],
      },
    ],
  },
  {
    name: 'in-flight',
    steps: [
      {
        label: 'Edit during push before both a stale winner and a successful acknowledgement',
        set: 'space',
        writes: [program('a', 'Sent'), program('b', 'Sent'), program('c', 'Slow clock')],
        peer: [program('a', 'Stale winner', 20), program('c', 'Take this winner', 30)],
        duringPush: [program('a', 'Edited again', 30), program('b', 'Different in the same millisecond')],
      },
      {
        label: 'A strictly newer deletion replaces the dirty equal-time survivor',
        set: 'space', pullOnly: true,
        peer: [{ kind: 'programs', data: { ...base('b', 11), deletedAt: start + 11 } }],
      },
      { label: 'Only the outstanding edit goes up again', set: 'space' },
    ],
  },
  {
    name: 'refused-siblings',
    client: true,
    steps: [
      {
        label: 'The client can add a one-off day while two other days are refused',
        set: 'space',
        writes: [day('retry', 'Local'), day('replace', 'Local'), day('valid', 'One-off', ONE_OFFS_ID)],
      },
      {
        label: 'Do not retry or overwrite a refused day at equal time',
        set: 'space', peer: [day('replace', 'Equal time')],
      },
      {
        label: 'A newer trainer day clears just its refusal',
        set: 'space', peer: [day('replace', 'Newer', 'p', 11)],
      },
      {
        label: 'Retry just the edited day, now an allowed one-off',
        set: 'space', writes: [day('retry', 'Edited', ONE_OFFS_ID, 40)],
      },
    ],
  },
];
