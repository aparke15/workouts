import { isDeepStrictEqual } from 'node:util';
import { SHOWN_SPACE, db, type AccountKind, type RecordKind } from '../../../src/db/db';
import { phoneSnapshot } from '../../../src/sync/backup';
import { MAX_AHEAD_MS, MAX_SPACE_ROW_BYTES, type Backup, type BackupSpaceInfo, type KindRows, type RestoreContext } from '../../../src/domain/backup';
import { planIdFor } from '../../../src/domain/ids';
import { ONE_OFFS_ID } from '../../../src/domain/oneOff';
import type { BaseRecord, ID } from '../../../src/domain/types';
import { REFUSED_PREFIX, type RemoteRow, type SyncKind } from '../../../src/sync/replicator';
import type { SpaceInfo } from '../../../src/sync/status';
import type { CaseDef, Harness } from '../harness';
import { dayNamed, exerciseNamed } from '../views';
import { log, parityProgram } from './program';

const clone = <T>(v: T): T => JSON.parse(JSON.stringify(v)) as T;

/** Every row here is marked as pushed: what a finished sync leaves (fixture plumbing, not a web function). */
const markAllPushed = (h: Harness) => h.do('fixture.markAllPushed');

/** Records, as a diagnostic, whether a parser's output (step `parsed`, at `path`) is structurally the file it read (step `file`). */
function sameAsFile(h: Harness, code: string, file: number, parsed: number, path: (r: unknown) => unknown = (r) => r): void {
  h.diagnose(code, { file: `step:${file}.result`, parsed: `step:${parsed}.result`, equal: isDeepStrictEqual(h.ctx.results.get(file), path(h.ctx.results.get(parsed))) });
}

/** A record set as the server serves it (src/sync/replicator.ts RemoteRow), rev counted from `firstRev`, kinds in push order. */
const serverRows = <K extends SyncKind>(rows: KindRows<K>, firstRev: number): RemoteRow<K>[] => {
  let rev = firstRev;
  const out: RemoteRow<K>[] = [];
  for (const k of Object.keys(rows) as K[]) for (const r of rows[k] ?? []) out.push({ kind: k, id: r.id, data: r, updated_at: r.updatedAt, rev: rev++ });
  return out;
};

const phone: CaseDef = {
  name: 'backup-phone-v1',
  title: 'B1: a liftlog-backup v1 file from this phone alone, with deletion markers and account rows, no sync bookkeeping; read back, summarized, nudge and storage line',
  journeys: ['B1', 'backup', 'local/nudge'],
  zone: 'America/Denver',
  start: '2026-11-30T21:00',
  async setup(h) {
    const { pid, upper } = await parityProgram(h, 'home');
    const bench = await exerciseNamed(upper, 'dumbbell bench press');
    await h.do('workout.startWorkout', { programId: pid, dayId: upper, week: 1 });
    await log(h, planIdFor(bench, 1, 1), { weight: 22.5, reps: 12 });
    await h.do('workout.finishWorkout');
    const gone = await h.do<ID>('repo.createProgram', { input: { name: 'abandoned', weeks: 1, isTemplate: false } });
    await h.do('repo.deleteProgram', { id: gone });
    await h.do('account.logBody', { input: { date: '2026-11-30', weight: 80.15, unit: 'kg' } });
    await h.do('account.updateAccountSettings', { patch: { unit: 'kg' } });
  },
  async run(h) {
    // 23:30 in Denver is the next day in UTC: the file is named by local date.
    h.at('2026-11-30T23:30');
    await h.do('backup.phoneSnapshot', { shown: null });
    const file = h.step;
    await h.do('backup.backupFileName', (at) => ({ at }));
    await h.do('backup.summarize', { file: h.ref(file) });
    await h.do('backup.rowCount', { rows: h.ref(file, 'spaces.0.records') });
    await h.do('backup.rowCount', { rows: h.ref(file, 'account') });
    await h.do('backup.parseBackup', (at) => ({ raw: h.ref(file), now: at }));
    sameAsFile(h, 'parseBackup-returns-the-file', file, h.step, (r) => (r as { backup: unknown }).backup);
    await h.do('backup.setLastExportAt', (at) => ({ at }));
    await h.do('backup.lastExportAt');
    await h.do('backup.firstDataAt');
    const shown: SpaceInfo = { id: 'space-coach', name: 'coach', role: 'client', personal: false, members: 2 };
    await h.do('db.setSetting', { key: SHOWN_SPACE, value: JSON.stringify(shown) });
    await h.do('backup.phoneSnapshot', { shown });
    const day = 86_400_000;
    const now = h.clock;
    const facts = [
      { syncOn: false, firstDataAt: now - 40 * day, workoutInProgress: false, now },
      { syncOn: false, firstDataAt: now - 40 * day, lastExportAt: now - 29 * day, workoutInProgress: false, now },
      { syncOn: true, firstDataAt: now - 40 * day, lastSyncedAt: now - day, workoutInProgress: false, now },
      { syncOn: false, firstDataAt: now - 40 * day, snoozedUntil: now + day, workoutInProgress: false, now },
      { syncOn: false, firstDataAt: now - 40 * day, workoutInProgress: true, now },
      { syncOn: false, workoutInProgress: false, now },
    ];
    for (const f of facts) await h.do('backup.backupNudge', { facts: f });
    for (const f of [
      { syncOn: false, waiting: 0, refused: 0, now },
      { syncOn: true, lastSyncedAt: now - 2 * 3600_000, waiting: 3, refused: 1, lastExportAt: now - 12 * day, now },
      { syncOn: true, lastSyncedAt: now - day, waiting: 0, loading: true, refused: 0, now },
    ]) {
      await h.do('backup.storageLine', { facts: f });
    }
  },
};

const personal: SpaceInfo = { id: 'space-mine', name: 'my programs', role: 'trainer', personal: true, members: 1 };
const coach: SpaceInfo = { id: 'space-coach', name: 'coach', role: 'client', personal: false, members: 2 };

const server: CaseDef = {
  name: 'backup-server-v1',
  title: 'B1/B3: a liftlog-backup v1 file from the server: every space (personal first), a client’s section holding only their training, this phone’s pending and refused rows laid over the shown space and the account',
  journeys: ['B1', 'B3', 'backup', 'S2'],
  zone: 'Europe/Dublin',
  start: '2026-10-01T08:00',
  notes: [
    'The server is an in-memory fixture (args.server): each space’s rows and the account’s, as the real one serves them (src/sync/replicator.ts RemoteRow), pulled in pages by rev.',
    'Overlay rule (src/domain/backup.ts overlay): a phone row that is pending or refused replaces the server’s when it is at least as new; otherwise the server’s stands.',
  ],
  async setup(h) {
    await h.do('db.setSetting', { key: SHOWN_SPACE, value: JSON.stringify(personal) });
    await parityProgram(h, 'mine');
    await h.do('account.updateAccountSettings', { patch: { unit: 'kg' } });
    await markAllPushed(h);
  },
  async run(h) {
    const pid = (await db.programs.toArray())[0]!.id;
    const upper = await dayNamed(pid, 'upper a');
    const bench = await exerciseNamed(upper, 'dumbbell bench press');
    // What the server holds now: what this phone pushed, the program renamed later on another device, and a weigh-in.
    const mine = (await phoneSnapshot(db)).spaces[0]!.records;
    const renamedAt = h.clock + 60_000;
    const serverMine: KindRows<RecordKind> = { ...mine, programs: mine.programs!.map((p) => (p.id === pid ? { ...p, name: 'renamed elsewhere', updatedAt: renamedAt } : p)) };
    const accountRows: KindRows<AccountKind> = {
      bodyEntries: [{ id: 'w-2026-09-30', date: '2026-09-30', unit: 'kg', weight: 77.7, createdAt: 5, updatedAt: 5 } as unknown as BaseRecord],
      accountSettings: (await db.recordTable('accountSettings').toArray()).map(({ dirty: _d, ...r }) => r),
    };
    // The coach's space: two of the trainer's programs, one of them trained in by this client.
    const coachRows: KindRows<RecordKind> = {
      programs: [
        { id: 'c-plan', name: 'coach plan', weeks: 1, notes: '', isTemplate: false, createdAt: 1, updatedAt: 1 },
        { id: 'c-next', name: 'next block', weeks: 1, notes: '', isTemplate: false, createdAt: 1, updatedAt: 1 },
      ] as unknown as BaseRecord[],
      days: [
        { id: 'c-day', programId: 'c-plan', name: 'day', order: 0, type: 'strength', createdAt: 1, updatedAt: 1 },
        { id: 'c-day2', programId: 'c-next', name: 'day', order: 0, type: 'strength', createdAt: 1, updatedAt: 1 },
      ] as unknown as BaseRecord[],
      setLogs: [{ id: 'c-log', programId: 'c-plan', exerciseId: 'c-ex', setPlanId: 'c-ex:w1:s1', week: 1, date: 2, done: true, actualWeight: 40, actualReps: 8, createdAt: 2, updatedAt: 2 }] as unknown as BaseRecord[],
      programStates: [{ id: 'c-plan', programId: 'c-plan', status: 'active', createdAt: 1, updatedAt: 1 }] as unknown as BaseRecord[],
    };
    const srvMine = serverRows(serverMine, 1);

    // Edits here not yet pushed: one older than the server's rename (the server's stands), a new log, a tie, and a refused row.
    h.atMs(renamedAt - 30_000);
    await h.do('repo.updateProgram', { id: pid, patch: { name: 'renamed here first' } });
    await log(h, planIdFor(bench, 1, 1), { weight: 25, reps: 8 });
    const tieAt = h.clock + 1000;
    const tie = { ...mine.days!.find((d) => d.id === upper)!, name: 'upper (server)', updatedAt: tieAt };
    srvMine.push({ kind: 'days', id: upper, data: tie, updated_at: tieAt, rev: srvMine.length + 1 });
    h.atMs(tieAt);
    await h.do('fixture.updateRow', { kind: 'days', id: upper, patch: { name: 'upper (phone)', updatedAt: tieAt } }, { note: 'a local edit with the same updatedAt as the server copy (a plain table write, marked pending)' });
    const row = await exerciseNamed(upper, 'cable row');
    await h.do(
      'fixture.refuse',
      { kind: 'exercises', id: row, patch: { notes: 'refused note', updatedAt: tieAt }, settingsKey: `${REFUSED_PREFIX}:${personal.id}`, refused: [{ kind: 'exercises', id: row, reason: 'invalid' }] },
      { note: 'an edit the server refused: kept here, no longer pending, listed as refused' },
    );
    await h.do('backup.overlay', { server: { days: [tie] }, phone: { days: [{ ...tie, name: 'upper (phone)' }] }, pending: [`days:${upper}`] }, { note: 'the tie: the phone row wins at the same updatedAt' });
    const srv = { spaces: { [personal.id]: srvMine, [coach.id]: serverRows(coachRows, 1) }, account: serverRows(accountRows, 1) };
    await h.do('backup.serverSnapshot', { spaces: [coach, personal], shown: personal, server: srv });
    await h.do('backup.clientTraining', { rows: coachRows });
    await h.do('backup.serverSnapshot', { spaces: [], shown: personal, server: { spaces: {}, account: srv.account } }, { note: 'not in a space the server listed: what is here still goes in' });
    // Two versions of one planned set: the newer row, with the goal someone set last (domain/goalMerge.ts).
    const worked = { ...mine.setPlans!.find((p) => p.id === planIdFor(bench, 1, 2))!, updatedAt: tieAt };
    const chosen = { ...worked, override: { weight: 30, reps: 8, propagate: false }, overrideAt: tieAt - 2000, updatedAt: tieAt - 2000 };
    const pending = [`setPlans:${worked.id}`];
    await h.do('backup.overlay', { server: { setPlans: [worked] }, phone: { setPlans: [chosen] }, pending }, { note: 'a goal set by hand here goes into the server’s newer row' });
    await h.do('backup.overlay', { server: { setPlans: [chosen] }, phone: { setPlans: [worked] }, pending }, { note: 'and a goal set elsewhere into our newer row' });
  },
};

const merge: CaseDef = {
  name: 'backup-merge-restore',
  title: 'B1/B3: restoring a backup merges record by record: newer local wins, ties stay local, a newer incoming deletion applies, rows only in the file are added; a repeat restore adds nothing; restore targets and a client’s restore',
  journeys: ['B1', 'B3', 'restore', 'backup'],
  zone: 'America/Toronto',
  start: '2026-03-02T19:00',
  notes: ['The file read (args.raw) is the phone’s own earlier backup with edits made to it: what another device would have written. The plan is made against the rows here (db/backup.ts localLookup) and applied in one transaction, inside undoable, as the account screen does.'],
  async setup(h) {
    const { upper } = await parityProgram(h, 'restore me');
    const bench = await exerciseNamed(upper, 'dumbbell bench press');
    await log(h, planIdFor(bench, 1, 1), { weight: 22.5, reps: 10 });
    await log(h, planIdFor(bench, 1, 2), { weight: 22.5, reps: 9 });
    await h.do('account.logBody', { input: { date: '2026-03-02', weight: 90.05, unit: 'kg' } });
  },
  async run(h) {
    const pid = (await db.programs.toArray())[0]!.id;
    const upper = await dayNamed(pid, 'upper a');
    const lower = await dayNamed(pid, 'lower a');
    const bench = await exerciseNamed(upper, 'dumbbell bench press');
    const row = await exerciseNamed(upper, 'cable row');
    const earlier = await h.do<Backup>('backup.phoneSnapshot', { shown: null });
    // Edits here after the backup: the program renamed (newer here than the file's copy).
    await h.do('repo.updateProgram', { id: pid, patch: { name: 'renamed after the backup' } });
    // The file as another device left it later on.
    const file = clone(earlier);
    const rec = file.spaces[0]!.records;
    const later = h.clock + 3600_000;
    const b1 = planIdFor(bench, 1, 1);
    rec.setLogs = rec.setLogs!.map((l) => ((l as BaseRecord & { setPlanId?: string }).setPlanId === b1 ? { ...l, actualReps: 11, updatedAt: later } : l));
    rec.days = rec.days!.map((d) => (d.id === lower ? { ...d, name: 'legs (same time, other text)' } : d));
    rec.exercises = rec.exercises!.map((e) => (e.id === row ? { ...e, deletedAt: later, updatedAt: later } : e));
    rec.programs = rec.programs!.map((p) => (p.id === pid ? { ...p, name: 'older name in the file' } : p));
    rec.programs.push({ id: 'from-file', name: 'only in the file', weeks: 1, notes: '', isTemplate: false, createdAt: later, updatedAt: later } as unknown as BaseRecord);
    file.account.bodyEntries = [...(file.account.bodyEntries ?? []), { id: 'w-2026-03-01', date: '2026-03-01', unit: 'kg', weight: 90.4, createdAt: later, updatedAt: later } as unknown as BaseRecord];
    h.atMs(later + 60_000);
    await h.do('backup.parseBackup', (at) => ({ raw: file, now: at }));
    const parsed = h.step;
    await h.do('backup.describeSkipped', { skipped: h.ref(parsed, 'skipped') });
    const ctxs: RestoreContext[] = [
      { syncOn: false },
      { syncOn: true },
      { syncOn: true, shown: { id: 'space-mine', name: 'my programs', role: 'trainer', personal: true } },
      { syncOn: true, shown: { id: 'space-coach', name: 'coach', role: 'client', personal: false } },
    ];
    const sections: BackupSpaceInfo[] = [
      { id: null, name: 'this phone', role: 'trainer', personal: true },
      { id: 'space-other', name: 'other personal', role: 'trainer', personal: true },
      { id: 'space-coach', name: 'coach', role: 'client', personal: false },
      { id: 'space-coach-2', name: 'another coach', role: 'client', personal: false },
      { id: 'space-client', name: 'sam', role: 'trainer', personal: false },
    ];
    for (const ctx of ctxs) for (const section of sections) await h.do('backup.restoreTarget', { section, ctx });
    const restore = { section: h.ref(parsed, 'backup.spaces.0'), account: h.ref(parsed, 'backup.account'), asClient: false };
    await h.do('backup.planRestore', restore);
    const plan = h.step;
    await h.do('backup.describeCounts', { counts: h.ref(plan, 'space') });
    await h.do('undo.undoable', { op: 'backup.applyRestore', args: { plan: h.ref(plan) } });
    await h.checkpoint('after the first restore');
    await h.do('backup.planRestore', restore, { note: 'the same file again' });
    await h.do('backup.applyRestore', { plan: h.ref(h.step) });
    // A client's section restores only their training and one-off structure.
    const clientRows: KindRows<RecordKind> = {
      programs: [
        { id: 'c-plan', name: 'coach plan', weeks: 1, notes: '', isTemplate: false, createdAt: 1, updatedAt: 1 },
        { id: ONE_OFFS_ID, name: 'one-off', weeks: 1, notes: '', isTemplate: false, createdAt: 1, updatedAt: 1 },
      ] as unknown as BaseRecord[],
      days: [{ id: 'oo-day', programId: ONE_OFFS_ID, name: 'travel', order: 0, type: 'strength', createdAt: 1, updatedAt: 1 }] as unknown as BaseRecord[],
      setPlans: [{ id: 'c-ex:w1:s1', programId: 'c-plan', exerciseId: 'c-ex', week: 1, setNumber: 1, createdAt: 1, updatedAt: 1 }] as unknown as BaseRecord[],
      setLogs: [{ id: 'c-log', programId: 'c-plan', exerciseId: 'c-ex', setPlanId: 'c-ex:w1:s1', week: 1, date: 2, done: true, actualWeight: 40, actualReps: 8, createdAt: 2, updatedAt: 2 }] as unknown as BaseRecord[],
      noteReplies: [{ id: 'c-ex:w1:reply', programId: 'c-plan', exerciseId: 'c-ex', week: 1, text: 'nice', createdAt: 2, updatedAt: 2 }] as unknown as BaseRecord[],
    };
    for (const k of Object.keys(clientRows) as RecordKind[]) for (const r of clientRows[k]!) await h.do('backup.clientMayPush', { kind: k, row: r });
    await h.do('backup.planRestore', { section: { records: clientRows }, account: {}, asClient: true });
    await h.do('repo.listPrograms');
    // A goal set by hand in the file goes into our newer row, and ours into the file's.
    const bench2 = planIdFor(await exerciseNamed(upper, 'dumbbell bench press'), 2, 1);
    const withGoal = async (weight: number, chosenAgo: number, rowAgo: number) => {
      const { dirty: _d, ...row } = (await db.recordTable('setPlans').get(bench2))!;
      return { section: { records: { setPlans: [{ ...row, override: { weight, reps: 8, propagate: false }, overrideAt: h.clock - chosenAgo, updatedAt: row.updatedAt - rowAgo }] } }, account: {}, asClient: false };
    };
    await h.do('backup.planRestore', await withGoal(30, 1000, 1), { note: 'an older row with a goal set by hand' });
    await h.do('backup.applyRestore', { plan: h.ref(h.step) });
    await h.checkpoint('after a goal set by hand came in');
    await h.do('backup.planRestore', await withGoal(20, 60_000, -1), { note: 'a newer row with a goal set earlier than ours' });
  },
};

const programFile: CaseDef = {
  name: 'program-export-import',
  title: 'B4: a liftlog v1 program export holds the program with its history; importing it twice makes two independent copies with every id remapped and slot ids rebuilt',
  journeys: ['B4', 'new-program', 'restore-program'],
  zone: 'Asia/Tokyo',
  start: '2026-04-01T06:00',
  notes: ['A removed set that still has a log keeps its slot id archived and the set made again in that slot has a fresh id (see program-regeneration); on import the live row takes the slot and the archived one a fresh id, its logs following.'],
  async setup(h) {
    const { pid, upper } = await parityProgram(h, 'to export');
    const bench = await exerciseNamed(upper, 'dumbbell bench press');
    const row = await exerciseNamed(upper, 'cable row');
    await h.do('workout.startWorkout', { programId: pid, dayId: upper, week: 1 });
    await log(h, planIdFor(bench, 1, 1), { weight: 22.5, reps: 12 });
    await log(h, planIdFor(bench, 1, 3), { weight: 22.5, reps: 8 });
    await h.do('repo.removeSet', { planId: planIdFor(bench, 1, 3), scope: 'week' });
    await h.do('repo.changeSetCount', { exerciseId: bench, week: 1, delta: 1, scope: 'week' });
    await h.do('notes.setExerciseNote', { exerciseId: bench, week: 1, text: 'grip wider' });
    await h.do('notes.setNoteReply', { exerciseId: bench, week: 1, text: 'ok' });
    await h.do('workout.finishWorkout');
    await h.do('repo.archiveExercise', { id: row });
  },
  async run(h) {
    const pid = (await db.programs.toArray()).find((p) => p.name === 'to export')!.id;
    await h.do('io.exportProgram', { programId: pid });
    const file = h.step;
    await h.do('io.parseExport', { raw: h.ref(file) });
    sameAsFile(h, 'parseExport-returns-the-file', file, h.step);
    const a = await h.do<ID>('io.importProgram', { data: h.ref(file) });
    const b = await h.do<ID>('io.importProgram', { data: h.ref(file) }, { note: 'the same file again' });
    await h.do('views.programView', { programId: a });
    await h.do('views.programView', { programId: b });
    await h.do('repo.listPrograms');
    await h.do('io.parseExport', { raw: h.ref(file, undefined, { $without: ['exerciseNotes', 'noteReplies', 'workouts'] }) }, { note: 'the file without the fields added after v1 shipped (notes, replies, workouts)' });
    await h.do('io.importProgram', { data: h.ref(h.step) });
    const bad: [string, unknown][] = [
      ['a backup file', { format: 'liftlog-backup', version: 1, spaces: [], account: {} }],
      ['not an object', [1]],
      ['another format', h.ref(file, undefined, { $merge: { format: 'strong' } })],
      ['version 2', h.ref(file, undefined, { $merge: { version: 2 } })],
      ['days missing', h.ref(file, undefined, { $without: ['days'] })],
      ['a malformed exercise', h.ref(file, undefined, { $merge: { exercises: [h.ref(file, 'exercises.0', { $merge: { defaultSets: 99 } })] } })],
      ['an id twice', h.ref(file, undefined, { $merge: { setLogs: [h.ref(file, 'setLogs.0'), h.ref(file, 'setLogs.0')] } })],
    ];
    for (const [what, raw] of bad) await h.do('io.parseExport', { raw }, { expectError: true, note: what });
  },
};

const row = (o: Record<string, unknown>) => o;

const badFiles: CaseDef = {
  name: 'malformed-backup-files',
  title: 'B2: backup files refused outright (wrong format or version, damaged) and rows left out with counts (unknown kind, invalid, too large, dated ahead)',
  journeys: ['B2', 'restore'],
  zone: 'UTC',
  start: '2026-12-01T12:00',
  notes: [
    'Truncated JSON fails in JSON.parse before parseBackup; its message is the platform’s own, so it is not a fixture.',
    `The row-count caps (100,000 space rows, 20,000 account rows) are not exercised: a file over them is too large to keep in the repository. Byte (${MAX_SPACE_ROW_BYTES}) and time (${MAX_AHEAD_MS} ms ahead) limits are.`,
  ],
  async run(h) {
    const now = h.clock;
    const good = { format: 'liftlog-backup', version: 1, exportedAt: '2026-12-01T00:00:00.000Z', source: 'phone', spaces: [{ id: null, name: 'this phone', role: 'trainer', personal: true, records: {} }], account: {} };
    const prog = (id: string, extra: Record<string, unknown> = {}) => row({ id, name: 'p', weeks: 1, notes: '', isTemplate: false, createdAt: 1, updatedAt: 1, ...extra });
    const withRecords = (records: unknown, account: unknown = {}) => ({ ...good, spaces: [{ ...good.spaces[0], records }], account });
    const refused: [string, unknown][] = [
      ['a program export', { format: 'liftlog', version: 1 }],
      ['another format', { format: 'something', version: 1 }],
      ['not an object', 'liftlog-backup'],
      ['version 2', { ...good, version: 2 }],
      ['version as a string', { ...good, version: '1' }],
      ['version 0', { ...good, version: 0 }],
      ['spaces not a list', { ...good, spaces: {} }],
      ['account missing', { ...good, account: undefined }],
      ['a section with role coach', { ...good, spaces: [{ ...good.spaces[0], role: 'coach' }] }],
      ['a section with an empty id', { ...good, spaces: [{ ...good.spaces[0], id: '' }] }],
      ['a section without records', { ...good, spaces: [{ id: null, name: 'x', role: 'trainer', personal: true }] }],
      ['a kind that is not a list', withRecords({ programs: {} })],
      ['a record twice', withRecords({ programs: [prog('p1'), prog('p1')] })],
    ];
    for (const [what, raw] of refused) await h.do('backup.parseBackup', { raw, now }, { expectError: true, note: what });
    await h.do('backup.notABackup', { raw: { format: 'liftlog' } });
    const skips = withRecords(
      {
        programs: [prog('ok'), prog('bad', { weeks: 0 }), prog('huge', { notes: 'n'.repeat(MAX_SPACE_ROW_BYTES) }), prog('ahead', { updatedAt: now + MAX_AHEAD_MS + 1 }), prog('just-ahead', { updatedAt: now + MAX_AHEAD_MS })],
        exerciseVideos: [{ id: 'v1', updatedAt: 1 }, { id: 'v2', updatedAt: 1 }],
      },
      { bodyEntries: [{ id: 'w-2026-12-01', date: '2026-12-01', unit: 'kg', weight: 2000, updatedAt: 1 }], moods: [{ id: 'm1', updatedAt: 1 }] },
    );
    await h.do('backup.parseBackup', { raw: skips, now }, { note: 'rows left out' });
    await h.do('backup.describeSkipped', { skipped: h.ref(h.step, 'skipped') });
  },
};

export const FILE_CASES: CaseDef[] = [phone, server, merge, programFile, badFiles];
