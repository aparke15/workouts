import 'fake-indexeddb/auto';
import { vi } from 'vitest';
import { db } from '../../src/db/db';
import { ACCOUNT_KINDS, RECORD_KINDS, type Kind } from '../../src/domain/kinds';
import type { BaseRecord } from '../../src/domain/types';
import { canonicalJson, compareKeys, toJsonValue } from './canonical';
import { OPS, resolveRefs, type OpType, type StepContext } from './ops';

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

export type ActionType = OpType;

export interface ActionError {
  name: string;
  message: string;
}

export interface Action {
  step: number;
  type: ActionType;
  /** The operation's name in the registry (scripts/parity/ops.ts; the README's operation table gives its function, arguments and result). */
  op: string;
  /** Its arguments, complete: literal values, or `{"$ref": "step:N.result…"}` for an earlier step's recorded result. */
  args: unknown;
  /** Set when the result is a projection the registry defines, not the function's own return value. */
  projection?: true;
  /** A human note; never an input. */
  note?: string;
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

export const errorOf = (e: unknown): ActionError =>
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

type Args = Record<string, unknown>;

export interface DoOptions {
  /** The step is meant to throw: its error is recorded (and a diagnostic added). Any other error stops the generator. */
  expectError?: boolean;
  /** A short human note kept on the action (never an input). */
  note?: string;
}

/** Canonical JSON parsed back: exactly what a fixture holds for `v`. */
export const recordedForm = (v: unknown): unknown => JSON.parse(canonicalJson(v)) as unknown;

/** Runs an operation from its committed arguments: references resolved, then the registry's function. Shared by the generator and the replay test. */
export async function runOp(op: string, recordedArgs: unknown, ctx: StepContext, step: number): Promise<unknown> {
  const def = OPS[op];
  if (!def) throw new Error(`step ${step}: unknown operation ${op}`);
  const args = resolveRefs(recordedArgs, ctx);
  return def.run(args, ctx, step);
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
  readonly ctx: StepContext = { results: new Map(), undos: new Map() };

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

  /** The number of the last step recorded. */
  get step(): number {
    return this.setupActions.length + this.actions.length;
  }

  /** A reference to step `step`'s recorded result (or a path in it), for a later step's arguments. */
  ref(step: number, path?: string, extra: { $without?: string[]; $merge?: Args } = {}): Args {
    return { $ref: `step:${step}.result${path ? `.${path}` : ''}`, ...extra };
  }

  private list(): Action[] {
    return this.phase === 'setup' ? this.setupActions : this.actions;
  }

  /**
   * Runs one operation from the registry (ops.ts) and records it. Unless the case set the clock
   * since the last action, the clock first moves on by TICK_MS; only then are the arguments made
   * (a function gets the step's clock), turned into canonical JSON, parsed back and run, so the
   * arguments recorded are exactly the ones the operation ran with. Returns the operation's own
   * value (not the recorded form), for the case to read ids from.
   */
  // eslint-disable-next-line @typescript-eslint/no-explicit-any
  async do<T = any>(op: string, args: Args | ((at: number) => Args) = {}, opts: DoOptions = {}): Promise<T> {
    const def = OPS[op];
    if (!def) throw new Error(`unknown operation ${op} (add it to scripts/parity/ops.ts)`);
    if (!this.moved) this.atMs(this.now + TICK_MS);
    this.moved = false;
    const step = this.step + 1;
    const recordedArgs = recordedForm(typeof args === 'function' ? args(this.now) : args);
    const action: Action = { step, type: def.type, op, args: recordedArgs, at: this.now, atUtc: new Date(this.now).toISOString(), atLocal: localIso(this.now, this.zone), ids: [] };
    if (def.projection) action.projection = true;
    if (opts.note) action.note = opts.note;
    this.list().push(action);
    this.drawn = [];
    resolveRefs(recordedArgs, this.ctx); // a bad reference is the case's mistake, never an expected error
    let value: unknown;
    try {
      value = await runOp(op, recordedArgs, this.ctx, step);
    } catch (e) {
      if (!opts.expectError) throw e;
      action.error = errorOf(e);
      action.ids = [...this.drawn];
      this.diagnostics.push({ step, code: 'error', detail: { op, ...action.error } });
      return undefined as T;
    }
    if (opts.expectError) throw new Error(`step ${step} ${op}: expected an error, got ${canonicalJson(value)}`);
    action.result = recordedForm(value);
    this.ctx.results.set(step, action.result);
    action.ids = [...this.drawn];
    return value as T;
  }

  /** Every row as it stands now, kept in the case under `label`. */
  async checkpoint(label: string): Promise<void> {
    this.checkpoints.push({ label, afterStep: this.step, rows: await snapshotRows() });
  }

  diagnose(code: string, detail: unknown): void {
    this.diagnostics.push({ step: this.step || undefined, code, detail: toJsonValue(detail) ?? null });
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

/**
 * Runs `fn` with a case's environment: the process zone, a fake clock, ids from `drawId` and an
 * empty database. Everything is put back afterwards (the zone as it was, real timers, the real
 * id source, the database closed), whether `fn` throws or not.
 */
export async function withCaseEnvironment<T>(zone: string, drawId: () => string, fn: () => Promise<T>): Promise<T> {
  const previousTz = process.env.TZ;
  // Deleting TZ doesn't make Node re-read the host zone, so remember the zone actually in effect.
  const previousZone = Intl.DateTimeFormat().resolvedOptions().timeZone;
  let ids: { mockRestore(): void } | undefined;
  try {
    useZone(zone);
    vi.useFakeTimers({ toFake: ['Date'] });
    ids = vi.spyOn(globalThis.crypto, 'randomUUID').mockImplementation(() => drawId() as `${string}-${string}-${string}-${string}-${string}`);
    await db.delete();
    await db.open();
    return await fn();
  } finally {
    ids?.mockRestore();
    vi.useRealTimers();
    db.close();
    if (previousTz === undefined) {
      process.env.TZ = previousZone;
      delete process.env.TZ;
    } else process.env.TZ = previousTz;
  }
}

/** Runs a case from an empty database and returns what it recorded. */
export async function runCase(def: CaseDef): Promise<CaseRun> {
  let h: Harness | undefined;
  return withCaseEnvironment(def.zone, () => h!.drawId(), async () => {
    const start = localMs(def.start);
    h = new Harness(def.zone, start);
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
  });
}

/** A record's row from the snapshot, for a case to read ids back. */
export const rowsOf = async <T extends BaseRecord>(kind: Kind): Promise<T[]> => (await db.recordTable(kind).toArray()).sort(byId) as unknown as T[];
