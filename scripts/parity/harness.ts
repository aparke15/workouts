import 'fake-indexeddb/auto';
import { vi } from 'vitest';
import { db } from '../../src/db/db';
import { ACCOUNT_KINDS, RECORD_KINDS, type Kind } from '../../src/domain/kinds';
import type { BaseRecord } from '../../src/domain/types';
import { compareKeys, toJsonValue } from './canonical';

/*
 * Runs one parity case against the real web code (src/db on fake-indexeddb, src/domain) with a
 * fixed clock, a fixed local time zone and a counted id source, recording every action, its
 * result or error and the ids it drew, then the rows it left. See fixtures/parity/README.md.
 */

/** Ids the web code draws (crypto.randomUUID in src/db/db.ts newId) come from this counter: `…-000000000001`, `…-000000000002`, … */
export const ID_SCHEME = '00000000-0000-4000-8000-{12-digit counter from 1}';
export const idAt = (n: number): string => `00000000-0000-4000-8000-${String(n).padStart(12, '0')}`;

/** How far the clock moves between two actions when a case doesn't set it. */
export const TICK_MS = 1000;

export type ActionType = 'command' | 'query' | 'check';

export interface ActionError {
  name: string;
  message: string;
}

export interface Action {
  step: number;
  type: ActionType;
  /** The reference function, as `module.function` under src/ (see the README's operation table). */
  op: string;
  args: unknown;
  /** The clock during the action (epoch ms, its UTC instant and the case zone's local time). */
  at: number;
  atUtc: string;
  atLocal: string;
  /** Ids drawn during the action, in order. */
  ids: string[];
  result?: unknown;
  error?: ActionError;
}

export interface Rows {
  /** Space records by kind, rows by id (sync bookkeeping left out). */
  space: Partial<Record<Kind, unknown[]>>;
  /** Account records by kind, rows by id. */
  account: Partial<Record<Kind, unknown[]>>;
  /** This phone's local tables: settings (JSON values decoded) and a first load's staged rows. */
  local: { settings: unknown[]; staged: unknown[] };
  /** `kind:id` of every record marked as changed here and not yet pushed (the `dirty` mark), sorted. */
  pending: string[];
}

export interface Checkpoint {
  label: string;
  /** The last step before it. */
  afterStep: number;
  rows: Rows;
}

export interface Diagnostic {
  step?: number;
  code: string;
  detail: unknown;
}

export interface CaseDef {
  name: string;
  title: string;
  /** Journey ids it stands for (W1–W4, B1–B4, S1–S5) and e2e spec names (without .spec.ts). */
  journeys: string[];
  /** IANA zone the case runs in (process.env.TZ). */
  zone: string;
  /** The clock at the start, local time in `zone` (YYYY-MM-DDTHH:MM[:SS]). */
  start: string;
  notes?: string[];
  /** Actions that build the starting state; their rows are `initial`. */
  setup?: (h: Harness) => Promise<void>;
  run: (h: Harness) => Promise<void>;
}

export interface CaseRun {
  setup: Action[];
  initial: Rows;
  actions: Action[];
  expected: Rows;
  checkpoints: Checkpoint[];
  diagnostics: Diagnostic[];
  ids: { setup: string[]; actions: string[] };
  start: { ms: number; utc: string; local: string };
}

const errorOf = (e: unknown): ActionError =>
  e instanceof Error ? { name: e.name === 'Error' ? 'Error' : e.name, message: e.message } : { name: 'Thrown', message: String(e) };

/** The local wall time of `ms` in `zone`, with its UTC offset: 2026-03-08T03:30:00-04:00. */
export function localIso(ms: number, zone: string): string {
  const parts = Object.fromEntries(
    new Intl.DateTimeFormat('en-US', { timeZone: zone, hourCycle: 'h23', year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', second: '2-digit', timeZoneName: 'longOffset' })
      .formatToParts(new Date(ms))
      .map((p) => [p.type, p.value]),
  );
  const off = parts['timeZoneName'] === 'GMT' ? '+00:00' : String(parts['timeZoneName']).replace('GMT', '');
  const frac = ms % 1000 === 0 ? '' : `.${String(((ms % 1000) + 1000) % 1000).padStart(3, '0')}`;
  return `${parts['year']}-${parts['month']}-${parts['day']}T${parts['hour']}:${parts['minute']}:${parts['second']}${frac}${off}`;
}

/** Epoch ms of a local wall time in the process zone (set to the case's), the way the app's own date inputs read one. */
export function localMs(local: string): number {
  const m = /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})(?::(\d{2}))?$/.exec(local);
  if (!m) throw new Error(`not a local time: ${local}`);
  const [, y, mo, d, h, mi, s] = m.map((x) => Number(x ?? 0)) as number[];
  return new Date(y!, mo! - 1, d!, h!, mi!, s!).getTime();
}

const byId = (a: { id?: unknown }, b: { id?: unknown }) => compareKeys(String(a.id), String(b.id));

/** Every row in the database, as the fixtures hold it. */
export async function snapshotRows(): Promise<Rows> {
  const pending: string[] = [];
  const read = async (kinds: readonly Kind[]) => {
    const out: Partial<Record<Kind, unknown[]>> = {};
    for (const k of kinds) {
      const rows = (await db.recordTable(k).toArray()).sort(byId);
      out[k] = rows.map((r) => {
        const { dirty, ...rest } = r;
        if (dirty === 1) pending.push(`${k}:${r.id}`);
        return toJsonValue(rest);
      });
    }
    return out;
  };
  const space = await read(RECORD_KINDS);
  const account = await read(ACCOUNT_KINDS);
  const settings = (await db.settings.toArray())
    .sort((a, b) => compareKeys(a.key, b.key))
    .map(({ key, value }) => {
      try {
        const v = JSON.parse(value) as unknown;
        if (typeof v === 'object' && v !== null) return { key, json: toJsonValue(v) };
      } catch {
        // A plain string value.
      }
      return { key, value };
    });
  const staged = (await db.staged.toArray()).sort((a, b) => compareKeys(`${a.kind}:${a.id}`, `${b.kind}:${b.id}`)).map((s) => toJsonValue(s));
  return { space, account, local: { settings, staged }, pending: pending.sort(compareKeys) };
}

export class Harness {
  readonly zone: string;
  private now: number;
  private moved = true;
  private counter = 0;
  private drawn: string[] = [];
  private phase: 'setup' | 'actions' = 'setup';
  readonly setupActions: Action[] = [];
  readonly actions: Action[] = [];
  readonly checkpoints: Checkpoint[] = [];
  readonly diagnostics: Diagnostic[] = [];
  private readonly ids = { setup: [] as string[], actions: [] as string[] };
  /** Values a case keeps between actions (ids it made, undo functions). */
  readonly ref = new Map<string, unknown>();

  constructor(zone: string, start: number) {
    this.zone = zone;
    this.now = start;
    vi.setSystemTime(start);
  }

  /** The next id the web code draws. */
  drawId(): string {
    const id = idAt(++this.counter);
    this.drawn.push(id);
    this.ids[this.phase].push(id);
    return id;
  }

  /** The clock now (epoch ms). */
  get clock(): number {
    return this.now;
  }

  /** Sets the clock to a local wall time in the case zone; the next action runs at it. */
  at(local: string): number {
    return this.atMs(localMs(local));
  }

  /** Sets the clock to an epoch ms; the next action runs at it. */
  atMs(ms: number): number {
    this.now = ms;
    this.moved = true;
    vi.setSystemTime(ms);
    return ms;
  }

  /** Local wall time to epoch ms, in the case zone, without moving the clock. */
  ms(local: string): number {
    return localMs(local);
  }

  startActions(): void {
    this.phase = 'actions';
  }

  private list(): Action[] {
    return this.phase === 'setup' ? this.setupActions : this.actions;
  }

  /**
   * Runs one action and records it. Unless the case set the clock since the last action, the
   * clock first moves on by TICK_MS. An error is recorded (and a diagnostic added) only when
   * `expectError` says one is expected; any other error stops the generator.
   */
  async run<T>(type: ActionType, op: string, args: unknown, fn: () => Promise<T> | T, opts: { view?: (r: T) => unknown; expectError?: boolean } = {}): Promise<T> {
    if (!this.moved) this.atMs(this.now + TICK_MS);
    this.moved = false;
    this.drawn = [];
    const all = [...this.setupActions, ...this.actions];
    const step = all.length + 1;
    const action: Action = { step, type, op, args: toJsonValue(args) ?? null, at: this.now, atUtc: new Date(this.now).toISOString(), atLocal: localIso(this.now, this.zone), ids: [] };
    this.list().push(action);
    try {
      const r = await fn();
      if (opts.expectError) throw new Error(`step ${step} ${op}: expected an error, got ${JSON.stringify(toJsonValue(r))}`);
      action.result = toJsonValue(opts.view ? opts.view(r) : r) ?? null;
      action.ids = [...this.drawn];
      return r;
    } catch (e) {
      if (!opts.expectError || (e instanceof Error && e.message.startsWith(`step ${step} ${op}: expected an error`))) throw e;
      action.error = errorOf(e);
      action.ids = [...this.drawn];
      this.diagnostics.push({ step, code: 'error', detail: { op, ...action.error } });
      return undefined as T;
    }
  }

  command<T>(op: string, args: unknown, fn: () => Promise<T> | T, opts?: { view?: (r: T) => unknown; expectError?: boolean }): Promise<T> {
    return this.run('command', op, args, fn, opts);
  }

  query<T>(op: string, args: unknown, fn: () => Promise<T> | T, opts?: { view?: (r: T) => unknown; expectError?: boolean }): Promise<T> {
    return this.run('query', op, args, fn, opts);
  }

  /** A pure function of src/domain: no database, its result is the expectation. */
  check<T>(op: string, args: unknown, fn: () => T, opts?: { view?: (r: T) => unknown; expectError?: boolean }): Promise<T> {
    return this.run('check', op, args, fn, opts);
  }

  /** Every row as it stands now, kept in the case under `label`. */
  async checkpoint(label: string): Promise<void> {
    const all = [...this.setupActions, ...this.actions];
    this.checkpoints.push({ label, afterStep: all.length, rows: await snapshotRows() });
  }

  diagnose(code: string, detail: unknown): void {
    const all = [...this.setupActions, ...this.actions];
    this.diagnostics.push({ step: all.length || undefined, code, detail: toJsonValue(detail) ?? null });
  }

  get idsDrawn() {
    return this.ids;
  }
}

/** Sets the process time zone and checks that it took (Node reads TZ again when it's assigned). */
export function useZone(zone: string): void {
  process.env.TZ = zone;
  // Compared by offset, not name: ICU may report an alias (Asia/Kolkata as Asia/Calcutta).
  for (const probe of [Date.UTC(2026, 0, 15, 12), Date.UTC(2026, 6, 15, 12)]) {
    const parts = new Intl.DateTimeFormat('en-US', { timeZone: zone, timeZoneName: 'longOffset' }).formatToParts(new Date(probe));
    const name = parts.find((p) => p.type === 'timeZoneName')?.value ?? 'GMT';
    const m = /GMT([+-])(\d{2}):(\d{2})/.exec(name);
    const want = m ? (m[1] === '-' ? -1 : 1) * (Number(m[2]) * 60 + Number(m[3])) : 0;
    const seen = -new Date(probe).getTimezoneOffset();
    if (seen !== want) throw new Error(`time zone ${zone} did not take (local offset ${seen} min, want ${want}); run the parity generator in a forked process`);
  }
}

/** Runs a case from an empty database and returns what it recorded. */
export async function runCase(def: CaseDef): Promise<CaseRun> {
  useZone(def.zone);
  vi.useFakeTimers({ toFake: ['Date'] });
  const start = localMs(def.start);
  const h = new Harness(def.zone, start);
  const ids = vi.spyOn(globalThis.crypto, 'randomUUID').mockImplementation(() => h.drawId() as `${string}-${string}-${string}-${string}-${string}`);
  try {
    await db.delete();
    await db.open();
    await def.setup?.(h);
    const initial = await snapshotRows();
    h.startActions();
    await def.run(h);
    const expected = await snapshotRows();
    return {
      setup: h.setupActions,
      initial,
      actions: h.actions,
      expected,
      checkpoints: h.checkpoints,
      diagnostics: h.diagnostics,
      ids: h.idsDrawn,
      start: { ms: start, utc: new Date(start).toISOString(), local: localIso(start, def.zone) },
    };
  } finally {
    ids.mockRestore();
    vi.useRealTimers();
    db.close();
  }
}

/** A record's row from the snapshot, for a case to read ids back. */
export const rowsOf = async <T extends BaseRecord>(kind: Kind): Promise<T[]> => (await db.recordTable(kind).toArray()).sort(byId) as unknown as T[];
