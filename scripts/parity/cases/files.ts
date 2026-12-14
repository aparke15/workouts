import { SHOWN_SPACE, db, setSetting, type AccountKind, type RecordKind } from '../../../src/db/db';
import { logBody, updateAccountSettings } from '../../../src/db/account';
import { applyRestore, firstDataAt, lastExportAt, localLookup, setLastExportAt } from '../../../src/db/backup';
import { exportProgram, importProgram, parseExport } from '../../../src/db/io';
import { setExerciseNote, setNoteReply } from '../../../src/db/notes';
import { archiveExercise, changeSetCount, createProgram, deleteProgram, removeSet, updateProgram } from '../../../src/db/repo';
import { undoable } from '../../../src/db/undo';
import { finishWorkout, startWorkout } from '../../../src/db/workout';
import {
  MAX_AHEAD_MS,
  MAX_SPACE_ROW_BYTES,
  backupFileName,
  backupNudge,
  clientMayPush,
  clientTraining,
  describeCounts,
  describeSkipped,
  notABackup,
  overlay,
  parseBackup,
  planRestore,
  restoreTarget,
  rowCount,
  storageLine,
  summarize,
  type Backup,
  type BackupSpaceInfo,
  type KindRows,
  type RestoreContext,
} from '../../../src/domain/backup';
import { planIdFor } from '../../../src/domain/ids';
import { ACCOUNT_KINDS, RECORD_KINDS, type Kind } from '../../../src/domain/kinds';
import { ONE_OFFS_ID } from '../../../src/domain/oneOff';
import type { BaseRecord, ID } from '../../../src/domain/types';
import { phoneSnapshot, serverSnapshot } from '../../../src/sync/backup';
import { REFUSED_PREFIX, type Remote, type RemoteRow, type SyncKind } from '../../../src/sync/replicator';
import type { SpaceInfo } from '../../../src/sync/status';
import type { CaseDef, Harness } from '../harness';
import { dayNamed, exerciseNamed, programView, programsView } from '../views';
import { log, parityProgram } from './program';

const clone = <T>(v: T): T => JSON.parse(JSON.stringify(v)) as T;

/** A file's content without its export time, which is the clock's (kept in the action's `at`). */
const fileView = (b: Backup) => b;

/** Every row here is marked as pushed: what a finished sync leaves (harness plumbing, not a web function). */
const markAllPushed = (h: Harness) =>
  h.command('fixture.markAllPushed', { note: 'clears every dirty mark, as a completed push would (db.syncWrite)' }, () =>
    db.syncWrite(async () => {
      for (const k of [...RECORD_KINDS, ...ACCOUNT_KINDS] as Kind[]) await db.recordTable(k).toCollection().modify((r) => void delete r.dirty);
    }),
  );

/** An in-memory server for one record set: rows by rev, pulled in pages as src/sync/replicator.ts asks. */
function memoryRemote<K extends SyncKind>(rows: RemoteRow<K>[]): Remote<K> {
  return {
    push: () => Promise.reject(new Error('read-only fixture server')),
    pull: async (after, limit, kinds) => rows.filter((r) => r.rev > after && kinds.includes(r.kind)).sort((a, b) => a.rev - b.rev).slice(0, limit),
  };
}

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
    await h.command('workout.startWorkout', { programId: pid, dayId: upper, week: 1 }, () => startWorkout(pid, upper, 1));
    await log(h, planIdFor(bench, 1, 1), { weight: 22.5, reps: 12 });
    await h.command('workout.finishWorkout', {}, () => finishWorkout(), { view: (w) => w?.id });
    const gone = await h.command('repo.createProgram', { name: 'abandoned', weeks: 1, isTemplate: false }, () => createProgram({ name: 'abandoned', weeks: 1, isTemplate: false }));
    await h.command('repo.deleteProgram', { id: gone }, () => deleteProgram(gone));
    await h.command('account.logBody', { input: { date: '2026-11-30', weight: 80.15, unit: 'kg' } }, () => logBody({ date: '2026-11-30', weight: 80.15, unit: 'kg' }));
    await h.command('account.updateAccountSettings', { patch: { unit: 'kg' } }, () => updateAccountSettings({ unit: 'kg' }));
  },
  async run(h) {
    // 23:30 in Denver is the next day in UTC: the file is named by local date.
    h.at('2026-11-30T23:30');
    const b = await h.command('backup.phoneSnapshot', { shown: null }, () => phoneSnapshot(db), { view: fileView });
    await h.check('backup.backupFileName', { at: h.clock }, () => backupFileName(h.clock));
    await h.check('backup.summarize', { file: 'the previous file' }, () => summarize(b));
    await h.check('backup.rowCount', { file: 'the previous file, every section and the account' }, () => rowCount(b.spaces[0]!.records) + rowCount(b.account));
    const parsed = await h.check('backup.parseBackup', { raw: 'the previous file as JSON', now: h.clock }, () => parseBackup(clone(b), h.clock), { view: (r) => ({ skipped: r.skipped, sameAsFile: JSON.stringify(r.backup) === JSON.stringify(b) }) });
    if (JSON.stringify(parsed.backup) !== JSON.stringify(b)) h.diagnose('note', 'parseBackup changed the file it read');
    await h.command('backup.setLastExportAt', { at: h.clock }, () => setLastExportAt(h.clock));
    await h.query('backup.lastExportAt', {}, () => lastExportAt());
    await h.query('backup.firstDataAt', {}, () => firstDataAt());
    const shown: SpaceInfo = { id: 'space-coach', name: 'coach', role: 'client', personal: false, members: 2 };
    await h.command('db.setSetting', { key: SHOWN_SPACE, value: shown }, () => setSetting(SHOWN_SPACE, JSON.stringify(shown)));
    await h.command('backup.phoneSnapshot', { shown }, () => phoneSnapshot(db, shown), { view: fileView });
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
    for (const f of facts) await h.check('backup.backupNudge', f, () => backupNudge(f));
    for (const f of [
      { syncOn: false, waiting: 0, refused: 0, now },
      { syncOn: true, lastSyncedAt: now - 2 * 3600_000, waiting: 3, refused: 1, lastExportAt: now - 12 * day, now },
      { syncOn: true, lastSyncedAt: now - day, waiting: 0, loading: true, refused: 0, now },
    ]) {
      await h.check('backup.storageLine', f, () => storageLine(f));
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
    'The server is an in-memory fixture (args.server): rows by rev, pulled in pages. The remote rows are the same JSON the real one serves (src/sync/replicator.ts RemoteRow).',
    'Overlay rule (src/domain/backup.ts overlay): a phone row that is pending or refused replaces the server’s when it is at least as new; otherwise the server’s stands.',
  ],
  async setup(h) {
    await h.command('db.setSetting', { key: SHOWN_SPACE, value: personal }, () => setSetting(SHOWN_SPACE, JSON.stringify(personal)));
    await parityProgram(h, 'mine');
    await h.command('account.updateAccountSettings', { patch: { unit: 'kg' } }, () => updateAccountSettings({ unit: 'kg' }));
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
    const srv = { mine: serverRows(serverMine, 1), coach: serverRows(coachRows, 1), account: serverRows(accountRows, 1) };

    // Edits here not yet pushed: one older than the server's rename (the server's stands), a new log, a tie, and a refused row.
    h.atMs(renamedAt - 30_000);
    await h.command('repo.updateProgram', { id: pid, patch: { name: 'renamed here first' } }, () => updateProgram(pid, { name: 'renamed here first' }));
    await log(h, planIdFor(bench, 1, 1), { weight: 25, reps: 8 });
    const tieAt = h.clock + 1000;
    const tie = { ...mine.days!.find((d) => d.id === upper)!, name: 'upper (server)', updatedAt: tieAt };
    srv.mine.push({ kind: 'days', id: upper, data: tie, updated_at: tieAt, rev: srv.mine.length + 1 });
    h.atMs(tieAt);
    await h.command('fixture.updateRow', { kind: 'days', id: upper, patch: { name: 'upper (phone)', updatedAt: tieAt }, note: 'a local edit with the same updatedAt as the server copy (a plain table write, marked pending)' }, () =>
      db.days.update(upper, { name: 'upper (phone)', updatedAt: tieAt }),
    );
    const refusedKey = `${REFUSED_PREFIX}:${personal.id}`;
    const row = await exerciseNamed(upper, 'cable row');
    await h.command('fixture.refuse', { exerciseId: row, note: 'an edit the server refused: marked refused and no longer pending' }, () =>
      db.syncWrite(async () => {
        await db.exercises.update(row, { notes: 'refused note', updatedAt: tieAt });
        await db.settings.put({ key: refusedKey, value: JSON.stringify([{ kind: 'exercises', id: row, reason: 'invalid' }]) });
      }),
    );
    await h.check('backup.overlay', { kind: 'days', note: 'the tie: the phone row wins at the same updatedAt' }, () =>
      overlay({ days: [tie] }, { days: [{ ...tie, name: 'upper (phone)' } as BaseRecord] }, new Set([`days:${upper}`])),
    );
    await h.command(
      'backup.serverSnapshot',
      { spaces: [coach, personal], shown: personal, server: srv },
      () =>
        serverSnapshot(db, {
          spaces: [coach, personal],
          shown: personal,
          remote: (id: ID) => memoryRemote(id === personal.id ? srv.mine : srv.coach),
          account: memoryRemote(srv.account),
        }),
      { view: fileView },
    );
    await h.check('backup.clientTraining', { rows: coachRows }, () => clientTraining(coachRows));
    await h.command('backup.serverSnapshot', { spaces: [], shown: personal, server: { account: srv.account }, note: 'not in a space the server listed: what is here still goes in' }, () =>
      serverSnapshot(db, { spaces: [], shown: personal, remote: () => memoryRemote([]), account: memoryRemote(srv.account) }),
    );
  },
};

const merge: CaseDef = {
  name: 'backup-merge-restore',
  title: 'B1/B3: restoring a backup merges record by record: newer local wins, ties stay local, a newer incoming deletion applies, rows only in the file are added; a repeat restore adds nothing; restore targets and a client’s restore',
  journeys: ['B1', 'B3', 'restore', 'backup'],
  zone: 'America/Toronto',
  start: '2026-03-02T19:00',
  notes: ['The file is the phone’s own earlier backup with edits made to it (args.file): what another device would have written. The plan is made against the rows here (db/backup.ts localLookup) and applied in one transaction, inside undoable, as the account screen does.'],
  async setup(h) {
    const { upper } = await parityProgram(h, 'restore me');
    const bench = await exerciseNamed(upper, 'dumbbell bench press');
    await log(h, planIdFor(bench, 1, 1), { weight: 22.5, reps: 10 });
    await log(h, planIdFor(bench, 1, 2), { weight: 22.5, reps: 9 });
    await h.command('account.logBody', { input: { date: '2026-03-02', weight: 90.05, unit: 'kg' } }, () => logBody({ date: '2026-03-02', weight: 90.05, unit: 'kg' }));
  },
  async run(h) {
    const pid = (await db.programs.toArray())[0]!.id;
    const upper = await dayNamed(pid, 'upper a');
    const lower = await dayNamed(pid, 'lower a');
    const bench = await exerciseNamed(upper, 'dumbbell bench press');
    const row = await exerciseNamed(upper, 'cable row');
    const earlier = await h.command('backup.phoneSnapshot', { shown: null }, () => phoneSnapshot(db), { view: fileView });
    // Edits here after the backup: the program renamed (newer here than the file's copy).
    await h.command('repo.updateProgram', { id: pid, patch: { name: 'renamed after the backup' } }, () => updateProgram(pid, { name: 'renamed after the backup' }));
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
    const { backup, skipped } = await h.check('backup.parseBackup', { raw: file, now: h.clock }, () => parseBackup(clone(file), h.clock), { view: (r) => ({ skipped: r.skipped }) });
    await h.check('backup.describeSkipped', { skipped }, () => describeSkipped(skipped));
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
    for (const ctx of ctxs) for (const s of sections) await h.check('backup.restoreTarget', { section: s, ctx }, () => restoreTarget(s, ctx));
    const plan = await h.query('backup.planRestore', { local: 'db/backup.ts localLookup', section: 0, asClient: false }, async () => planRestore(await localLookup(), backup.spaces[0], backup.account), {
      view: (p) => ({ space: p.space, account: p.account, programs: p.programs, put: p.put.map((x) => `${x.kind}:${x.row.id}`) }),
    });
    await h.check('backup.describeCounts', { counts: plan.space }, () => describeCounts(plan.space));
    await h.command('undo.undoable(backup.applyRestore)', { plan: 'the previous plan' }, () => undoable(() => applyRestore(plan)), { view: (u) => u.value });
    await h.checkpoint('after the first restore');
    const again = await h.query('backup.planRestore', { local: 'db/backup.ts localLookup', section: 0, asClient: false, repeat: true }, async () => planRestore(await localLookup(), backup.spaces[0], backup.account), {
      view: (p) => ({ space: p.space, account: p.account, programs: p.programs, put: p.put.map((x) => `${x.kind}:${x.row.id}`) }),
    });
    await h.command('backup.applyRestore', { plan: 'the repeat plan' }, () => applyRestore(again));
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
    for (const k of Object.keys(clientRows) as RecordKind[]) for (const r of clientRows[k]!) await h.check('backup.clientMayPush', { kind: k, id: r.id }, () => clientMayPush(k, r));
    await h.query('backup.planRestore', { local: 'db/backup.ts localLookup', section: { records: clientRows }, asClient: true }, async () => planRestore(await localLookup(), { records: clientRows }, {}, { asClient: true }), {
      view: (p) => ({ space: p.space, programs: p.programs, put: p.put.map((x) => `${x.kind}:${x.row.id}`) }),
    });
    await h.query('repo.listPrograms', {}, programsView);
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
    await h.command('workout.startWorkout', { programId: pid, dayId: upper, week: 1 }, () => startWorkout(pid, upper, 1));
    await log(h, planIdFor(bench, 1, 1), { weight: 22.5, reps: 12 });
    await log(h, planIdFor(bench, 1, 3), { weight: 22.5, reps: 8 });
    await h.command('repo.removeSet', { planId: planIdFor(bench, 1, 3), scope: 'week' }, () => removeSet(planIdFor(bench, 1, 3), 'week'));
    await h.command('repo.changeSetCount', { exerciseId: bench, week: 1, delta: 1, scope: 'week' }, () => changeSetCount(bench, 1, 1, 'week'));
    await h.command('notes.setExerciseNote', { exerciseId: bench, week: 1, text: 'grip wider' }, () => setExerciseNote(bench, 1, 'grip wider'));
    await h.command('notes.setNoteReply', { exerciseId: bench, week: 1, text: 'ok' }, () => setNoteReply(bench, 1, 'ok'));
    await h.command('workout.finishWorkout', {}, () => finishWorkout(), { view: (w) => w?.id });
    await h.command('repo.archiveExercise', { id: row }, () => archiveExercise(row));
  },
  async run(h) {
    const pid = (await db.programs.toArray()).find((p) => p.name === 'to export')!.id;
    const file = await h.query('io.exportProgram', { programId: pid }, () => exportProgram(pid));
    await h.check('io.parseExport', { raw: 'the previous file as JSON' }, () => parseExport(clone(file)), { view: (f) => JSON.stringify(f) === JSON.stringify(file) });
    const a = await h.command('io.importProgram', { data: 'the previous file' }, () => importProgram(clone(file)));
    const b = await h.command('io.importProgram', { data: 'the previous file, again' }, () => importProgram(clone(file)));
    await h.query('views.programView', { programId: a }, () => programView(a));
    await h.query('views.programView', { programId: b }, () => programView(b));
    await h.query('repo.listPrograms', {}, programsView);
    const older = clone(file) as unknown as Record<string, unknown>;
    delete older['exerciseNotes'];
    delete older['noteReplies'];
    delete older['workouts'];
    await h.command('io.importProgram', { data: 'the file without the fields added after v1 shipped (notes, replies, workouts)' }, () => importProgram(parseExport(clone(older))));
    const bad: [string, unknown][] = [
      ['a backup file', { format: 'liftlog-backup', version: 1, spaces: [], account: {} }],
      ['not an object', [1]],
      ['another format', { ...clone(file), format: 'strong' }],
      ['version 2', { ...clone(file), version: 2 }],
      ['days missing', (() => { const f = clone(file) as unknown as Record<string, unknown>; delete f['days']; return f; })()],
      ['a malformed exercise', { ...clone(file), exercises: [{ ...file.exercises[0], defaultSets: 99 }] }],
      ['an id twice', { ...clone(file), setLogs: [file.setLogs[0], file.setLogs[0]] }],
    ];
    for (const [what, raw] of bad) await h.check('io.parseExport', { case: what, raw }, () => parseExport(raw), { expectError: true });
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
    for (const [what, raw] of refused) await h.check('backup.parseBackup', { case: what, raw, now }, () => parseBackup(raw, now), { expectError: true });
    await h.check('backup.notABackup', { raw: { format: 'liftlog' } }, () => notABackup({ format: 'liftlog' }));
    const skips = withRecords(
      {
        programs: [prog('ok'), prog('bad', { weeks: 0 }), prog('huge', { notes: 'n'.repeat(MAX_SPACE_ROW_BYTES) }), prog('ahead', { updatedAt: now + MAX_AHEAD_MS + 1 }), prog('just-ahead', { updatedAt: now + MAX_AHEAD_MS })],
        exerciseVideos: [{ id: 'v1', updatedAt: 1 }, { id: 'v2', updatedAt: 1 }],
      },
      { bodyEntries: [{ id: 'w-2026-12-01', date: '2026-12-01', unit: 'kg', weight: 2000, updatedAt: 1 }], moods: [{ id: 'm1', updatedAt: 1 }] },
    );
    const r = await h.check('backup.parseBackup', { case: 'rows left out', raw: skips, now }, () => parseBackup(skips, now));
    await h.check('backup.describeSkipped', { skipped: r.skipped }, () => describeSkipped(r.skipped));
  },
};

export const FILE_CASES: CaseDef[] = [phone, server, merge, programFile, badFiles];
