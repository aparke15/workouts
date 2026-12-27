import { execFileSync } from 'node:child_process';
import { mkdirSync, readdirSync, readFileSync, writeFileSync } from 'node:fs';
import { expect, vi } from 'vitest';
import { db, getSetting, RESTORED_GOAL, type LiftDB, type Staged } from '../../../src/db/db';
import type { previewRestore } from '../../../src/db/backup';
import type { Backup } from '../../../src/domain/backup';
import { cursorKey, pendingCount } from '../../../src/sync/engine';
import type { RemoteRow } from '../../../src/sync/replicator';
import type { TestServer } from '../../../src/sync/testRemote';
import manifest from './v1-manifest.json';

export const scenarios = [
  'discovery', 'staged', 'clear', 'progression', 'swap', 'reswap', 'trained siblings sync',
  'trained siblings conflict', 'trained siblings stale', 'second stale', 'frozen',
] as const;
type Scenario = typeof scenarios[number];
const files = new Map<string, string>();
const verified = new Set<string>();
const serverTime = Date.UTC(2025, 0, 2);

async function snapshot(d: LiftDB, space: string) {
  const cursor = await getSetting(cursorKey(space), d);
  return {
    cursor: cursor ? JSON.parse(cursor) : null,
    loading: await d.loadingNow() ?? null,
    pending: await pendingCount(d),
    markers: (await d.settings.where('key').startsWith(RESTORED_GOAL).toArray())
      .map(({ key, value }) => ({ key, value: JSON.parse(value) })),
    staged: await d.staged.toArray(),
    programs: await d.programs.toArray(),
    exercises: await d.exercises.toArray(),
    plans: await d.setPlans.toArray(),
    logs: await d.setLogs.toArray(),
  };
}

type State = Awaited<ReturnType<typeof snapshot>>;
type Observation = State | { sameAs: 'settled' } | { kind: string; id: string }[];

export class Recording {
  private space = '';
  private inputs?: { backups: Backup[]; incoming?: RemoteRow[] };
  private operations: { op: string; at: number; args: unknown[]; ids: string[] }[] = [];
  private expected: Record<string, Observation> = {};
  private draws = 0;

  async start(server: TestServer) {
    await server.pg.exec(`
      create or replace function public.now_ms() returns bigint language sql stable as $$ select ${serverTime}::bigint $$;
      alter sequence public.records_rev restart with 1;
    `);
    vi.spyOn(crypto, 'randomUUID').mockImplementation(() => {
      const id = `00000000-0000-4000-8000-${String(++this.draws).padStart(12, '0')}` as const;
      this.operations.at(-1)?.ids.push(id);
      return id;
    });
  }

  begin(space: string, backup: Backup, second?: Backup) {
    this.space = space;
    this.inputs = { backups: second ? [backup, second] : [backup], incoming: second ? undefined : [] };
    this.step('restore', 0);
  }

  page(rows: RemoteRow[]) {
    this.inputs!.incoming!.push(...structuredClone(rows));
  }

  checkStaged(rows: Staged[], head: number) {
    expect(this.inputs!.incoming!.at(-1)?.rev).toBe(head);
    expect(rows.sort((a, b) => a.rev - b.rev)).toEqual(this.inputs!.incoming);
  }

  step(op: string, ...args: unknown[]) {
    this.operations.push({ op, at: Date.now(), args, ids: [] });
  }

  wrap<A extends unknown[], R>(op: string, fn: (...args: A) => R) {
    return (...args: A) => {
      if (this.inputs) this.step(op, ...args);
      return fn(...args);
    };
  }

  preview(label: string, preview: ReturnType<typeof previewRestore>) {
    this.step('preview', 1);
    this.expected[label] = preview.put.map(({ kind, row }) => ({ kind, id: row.id }));
  }

  async observe(label: string, d = db) {
    const state = await snapshot(d, this.space);
    if (label === 'conflict') {
      expect(state.loading?.space).toBe(this.space);
      expect(state.staged).toHaveLength(this.inputs!.incoming!.length);
      expect(state.markers.length).toBeGreaterThan(0);
    }
    // Compare independent reads before abbreviating repeated full states.
    if (label === 'retry' || label === 'peer') {
      expect(JSON.parse(JSON.stringify(state))).toEqual(JSON.parse(JSON.stringify(this.expected.settled)));
      this.expected[label] = { sameAs: 'settled' };
    } else {
      this.expected[label] = state;
    }
  }

  finish(name: Scenario, pass: number) {
    const coverage = manifest.cases[name];
    expect(this.operations.map(o => o.op)).toEqual(coverage.operations);
    expect(Object.keys(this.expected)).toEqual(coverage.expected);
    expect(this.operations.flatMap(o => o.ids)).toHaveLength(coverage.draws);
    expect(this.inputs?.backups.map(b => Object.values(b.spaces[0]!.records)
      .reduce((count, rows) => count + rows.length, 0))).toEqual(coverage.backupRows);
    expect(this.inputs?.incoming?.length ?? 0).toBe(coverage.incomingRows);
    const logCounts: Record<string, number> = {};
    for (const [label, state] of Object.entries(this.expected)) {
      if ('plans' in state) {
        expect(state.plans).toHaveLength(coverage.plans);
        logCounts[label] = state.logs.length;
      }
    }
    expect(logCounts).toEqual(coverage.logs);
    const fixture = {
      version: manifest.version, source: manifest.source, name, serverTime,
      inputs: { ...this.inputs, operations: this.operations }, expected: this.expected,
    };
    const bytes = JSON.stringify(fixture, null, 2).replaceAll(this.space, '10000000-0000-4000-8000-000000000000') + '\n';
    const file = name.replaceAll(' ', '-') + '.json';
    if (pass === 1) files.set(file, bytes);
    else {
      expect(bytes, file + ' is nondeterministic').toBe(files.get(file));
      verified.add(file);
    }
  }
}

export function checkFiles(mode: string) {
  expect(Object.keys(manifest.cases)).toEqual(scenarios);
  expect(manifest.version).toBe(1);
  expect(manifest.source).toMatch(/^[0-9a-f]{40}$/);
  expect(verified.size).toBe(scenarios.length);
  const dir = new URL('./v1/', import.meta.url);
  if (mode === 'write') {
    // The test is instrumented here. Keep the referenced app and SQL pinned.
    execFileSync('git', ['diff', '--exit-code', '--quiet', manifest.source, '--', 'src', 'supabase/schema.sql',
      ':(exclude)src/sync/restored-goals.test.ts']);
    mkdirSync(dir, { recursive: true });
  }
  for (const [file, bytes] of files) {
    const path = new URL(file, dir);
    if (mode === 'write') writeFileSync(path, bytes);
    expect(readFileSync(path, 'utf8'), file).toBe(bytes);
  }
  expect(readdirSync(dir).sort()).toEqual([...files.keys()].sort());
}
