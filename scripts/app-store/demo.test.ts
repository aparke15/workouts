import type { PGlite } from '@electric-sql/pglite';
import { execFile, fork } from 'node:child_process';
import { once } from 'node:events';
import { fileURLToPath } from 'node:url';
import { promisify } from 'node:util';
import { beforeAll, describe, expect, it } from 'vitest';
import { summarizeClient, type ClientRecords } from '../../src/domain/clients';
import type { RecordKind } from '../../src/domain/kinds';
import { currentWeek, nextDay } from '../../src/domain/progress';
import type { BodyEntry, Day, Exercise, SetLog, SetPlan } from '../../src/domain/types';
import { isValidAccountRecord, isValidRecord } from '../../src/domain/validate';
import { asUser, START_TIMEOUT_MS, startServer } from '../../src/sync/testServer';
import { buildDemo, type DemoSpace } from './demo-data';
import { fillDemo, type DemoAccount, type StoredRow } from './fill';
import { syntheticState } from './synthetic-state';

const WEDNESDAY = new Date(2026, 11, 16, 9, 41).getTime();
const DAY = 86_400_000;
const rowsOf = <T>(s: DemoSpace, kind: RecordKind) => s.rows.filter((r) => r.kind === kind).map((r) => r.data as unknown as T);
const space = (key: string, now = WEDNESDAY) => buildDemo(now).spaces.find((s) => s.key === key)!;
const records = (s: DemoSpace): ClientRecords => ({
  programs: rowsOf(s, 'programs'), states: rowsOf(s, 'programStates'), days: rowsOf(s, 'days'), exercises: rowsOf(s, 'exercises'),
  workouts: rowsOf(s, 'workouts'), logs: rowsOf(s, 'setLogs'), notes: rowsOf(s, 'exerciseNotes'), replies: rowsOf(s, 'noteReplies'),
});

describe('the made-up training', () => {
  it('is valid, unique and never in the future, whatever day it is made on', () => {
    // Across a week, a leap day and the March clock change.
    for (const now of [...Array.from({ length: 7 }, (_, i) => WEDNESDAY + i * DAY), new Date(2028, 1, 29, 0, 5).getTime(), new Date(2027, 2, 14, 12).getTime()]) {
      const demo = buildDemo(now);
      for (const s of demo.spaces) {
        expect(new Set(s.rows.map((r) => `${r.kind}:${r.data.id}`)).size).toBe(s.rows.length);
        for (const r of s.rows) {
          expect(isValidRecord(r.kind, r.data), `${r.kind} ${r.data.id}`).toBe(true);
          expect(r.data.id.startsWith('demo-')).toBe(true);
          expect(r.data.id.length).toBeLessThanOrEqual(100);
          expect(r.data.updatedAt).toBeLessThanOrEqual(now + 2 * 3600_000);
        }
      }
      for (const p of Object.values(demo.people)) for (const r of p.rows) expect(isValidAccountRecord(r.kind, r.data), `${r.kind} ${r.data.id}`).toBe(true);
    }
  });

  it('is the same every time for the same moment', () => {
    expect(buildDemo(WEDNESDAY)).toEqual(buildDemo(WEDNESDAY));
  });

  it('leaves the client partway through a week, stronger than they started', () => {
    const sam = space('sam');
    const mine = <T extends { programId: string }>(kind: RecordKind) => rowsOf<T>(sam, kind).filter((r) => r.programId === 'demo-sam-strength');
    const plans = mine<SetPlan>('setPlans');
    const snapshot = { weeks: 8, days: mine<Day>('days'), exercises: mine<Exercise>('exercises'), plans, logs: mine<SetLog>('setLogs') };
    expect(currentWeek(snapshot)).toBe(5);
    expect(nextDay(snapshot, 5)?.name).toBe('upper b');
    const squat = snapshot.exercises.find((x) => x.name === 'back squat')!;
    const weight = (week: number) => plans.find((p) => p.exerciseId === squat.id && p.week === week && p.setNumber === 1)!.goalWeight!;
    expect(weight(5)).toBeGreaterThan(weight(1));
  });

  it('gives the trainer someone to follow up with and notes to answer', () => {
    const flags = (key: string) => summarizeClient(records(space(key)), WEDNESDAY).flags.map((f) => f.kind);
    expect(flags('riley')).toContain('missed');
    expect(flags('sam')).toEqual(['notes']);
    expect(flags('jordan')).toEqual(['notes']);
  });

  it('becomes accounts for the simulator, with no address on screen that could be real', () => {
    const state = syntheticState(buildDemo(WEDNESDAY), WEDNESDAY);
    expect(state.memberships['synthetic-avery']).toHaveLength(5);
    expect(state.memberships['synthetic-sam']).toEqual([{ id: 'space-sam', role: 'client' }]);
    expect(state.places['space-sam']!.trainer).toBe('avery@example.com');
    expect(new Set(state.rows.map((r) => r.rev)).size).toBe(state.rows.length);
    for (const r of state.rows) expect(JSON.parse(r.data)).toMatchObject({ id: r.id });
  });
});

describe('filling the demo accounts', () => {
  const [trainerId, clientId, otherId] = [1, 2, 3].map((n) => `00000000-0000-4000-8000-00000000000${n}`) as [string, string, string];
  let pg: PGlite;
  // First filled a week ago: the server won't store a clock that runs ahead of its own.
  const later = Date.now();
  const now = later - 7 * DAY;

  const account = (id: string): DemoAccount => ({
    rpc: (name, args = {}) =>
      asUser(pg, id, async (tx) => {
        const names = Object.keys(args);
        const { rows } = await tx.query<Record<string, unknown>>(
          `select * from public.${name}(${names.map((n, i) => `${n} => $${i + 1}`).join(', ')})`,
          names.map((n) => (Array.isArray(args[n]) ? JSON.stringify(args[n]) : args[n])),
        );
        const only = rows.length === 1 ? Object.keys(rows[0]!) : [];
        return only.length === 1 && only[0] === name ? rows[0]![name] : rows;
      }),
    read: (id_) =>
      asUser(pg, id, async (tx) =>
        (await tx.query<StoredRow>(id_ ? 'select kind, id, data, updated_at from public.records where space_id = $1' : 'select kind, id, data, updated_at from public.account_records', id_ ? [id_] : [])).rows),
  });
  const live = (rows: StoredRow[]) => rows.filter((r) => r.data.deletedAt === undefined);
  const samSpace = async () => ((await account(clientId).rpc('my_spaces')) as { id: string; name: string }[])[0]!;

  beforeAll(async () => {
    pg = await startServer();
    for (const [i, id] of [trainerId, clientId, otherId].entries()) await pg.query('insert into auth.users (id, email) values ($1, $2)', [id, `demo${i}@example.test`]);
  }, START_TIMEOUT_MS);

  it('gives both people their data through the real rules, and changes nothing when run again', async () => {
    const report = await fillDemo(account(trainerId), account(clientId), now);
    expect(report.spaces).toEqual(['my programs', 'Sam', 'Riley', 'Jordan', 'Casey']);
    const sam = await samSpace();
    expect(sam.name).toBe('Sam');
    const want = buildDemo(now).spaces.find((s) => s.key === 'sam')!;
    // The client reads all of it, their notes and the trainer's reply included.
    expect(live(await account(clientId).read(sam.id))).toHaveLength(want.rows.length);
    const shared = (await account(trainerId).rpc('shared_body_entries', { p_space: sam.id })) as { data: BodyEntry }[];
    expect(shared.length).toBeGreaterThan(30);
    expect((await account(trainerId).rpc('shared_check_ins', { p_since: '2020-01-01' })) as unknown[]).toHaveLength(4);
    expect((await fillDemo(account(trainerId), account(clientId), now)).written).toBe(0);
  });

  it('puts back what a reviewer changed, and drops what they added', async () => {
    const sam = await samSpace();
    const client = account(clientId);
    const before = live(await client.read(sam.id));
    const log = before.find((r) => r.kind === 'setLogs')!;
    const at = Date.now();
    const push = (kind: string, data: object & { id: string }) => client.rpc('push_records', { p_space: sam.id, p_rows: [{ kind, id: data.id, data: { ...data, updatedAt: at }, updated_at: at }] });
    await push('setLogs', { ...log.data, done: false } as never);
    await push('setLogs', { ...log.data, id: 'typed-by-a-reviewer' } as never);
    expect((await fillDemo(account(trainerId), client, now)).written).toBe(2);
    const after = live(await client.read(sam.id));
    expect(after).toHaveLength(before.length);
    expect(after.find((r) => r.id === log.id)!.data).toMatchObject({ done: true });
  });

  it('moves the training up to today on a later run', async () => {
    await fillDemo(account(trainerId), account(clientId), later);
    const logs = live(await account(clientId).read((await samSpace()).id)).filter((r) => r.kind === 'setLogs').map((r) => (r.data as SetLog).date);
    const want = buildDemo(later).spaces.find((s) => s.key === 'sam')!.rows.filter((r) => r.kind === 'setLogs').map((r) => (r.data as SetLog).date);
    expect(Math.max(...logs)).toBe(Math.max(...want));
  });

  it("refuses accounts that aren't the demo's", async () => {
    const other = account(otherId);
    const at = Date.now();
    await other.rpc('push_account_records', { p_rows: [{ kind: 'bodyEntries', id: 'w-2026-01-01', data: { id: 'w-2026-01-01', date: '2026-01-01', unit: 'lb', weight: 150, updatedAt: at }, updated_at: at }] });
    await expect(fillDemo(other, account(clientId), now)).rejects.toThrow('did not write');
    await expect(fillDemo(account(trainerId), other, now)).rejects.toThrow('already used');
  });
});

describe('fill-demo.ts', () => {
  const path = (file: string) => fileURLToPath(new URL(file, import.meta.url));

  it('signs in with passwords or emailed codes, and with nothing else', async () => {
    const server = fork(path('../../e2e/fake-supabase.ts'), [], { execArgv: [], env: { ...process.env, FAKE_SUPABASE_PORT: '0' } });
    try {
      const [port] = (await once(server, 'message', { signal: AbortSignal.timeout(START_TIMEOUT_MS) })) as [number];
      const fill = (settings: Record<string, string>) =>
        promisify(execFile)(process.execPath, [path('fill-demo.ts')], {
          env: { PATH: process.env['PATH'], DEMO_SUPABASE_URL: `http://127.0.0.1:${port}`, DEMO_SUPABASE_KEY: 'local', ...settings },
        }).then((r) => r.stdout, (e: { stderr: string }) => e.stderr);
      const people = { DEMO_TRAINER_EMAIL: 'demo-trainer@example.test', DEMO_CLIENT_EMAIL: 'demo-client@example.test' };
      const passwords = { DEMO_TRAINER_PASSWORD: 'demo-password', DEMO_CLIENT_PASSWORD: 'demo-password' };
      expect(await fill({ ...people, ...passwords, DEMO_TRAINER_PASSWORD: 'wrong' })).toContain('trainer sign-in: Invalid login credentials');
      expect(await fill({ ...people, ...passwords, DEMO_TRAINER_EMAIL: 'someone@example.test' })).toContain('trainer sign-in: Invalid login credentials');
      expect(await fill({ ...people, ...passwords })).toMatch(/^Wrote \d+ records\. Spaces: my programs, Sam, Riley, Jordan, Casey\.$/m);
      expect(await fill({ ...people, DEMO_TRAINER_CODE: '123456', DEMO_CLIENT_CODE: '123456' })).toContain('Spaces: my programs, Sam');
      expect(await fill({ ...people, DEMO_TRAINER_CODE: '000000', DEMO_CLIENT_CODE: '123456' })).toContain('trainer sign-in: Token has expired');
    } finally {
      server.kill();
    }
  }, START_TIMEOUT_MS * 2);
});
