import { copiedIdFor, isCopiedId } from './ids';
import { LIMITS } from './checks';
import { remapForImport, type ImportRecords, type ProgramExport } from './programImport';
import type { Program, ID, SetLog } from './types';

/*
 * A Device copy (see GLOSSARY.md): this phone's version of a program, kept beside the server's
 * when a first load can't settle the two. It's a Program import of the phone's records: history,
 * archived exercises and the week it's on all stay. Unlike an import, records keep their own
 * times, and their ids say what they're copies of (ids.ts).
 */

const SUFFIX = / \(device copy \d{4}-\d{2}-\d{2}\)$/;

/** "block (device copy 2026-12-25)", by the phone's calendar. A copy of a copy gets the new date only. */
export function deviceCopyName(name: string, at: number): string {
  const d = new Date(at);
  const pad = (n: number) => String(n).padStart(2, '0');
  const suffix = ` (device copy ${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())})`;
  return name.replace(SUFFIX, '').slice(0, LIMITS.name - suffix.length) + suffix;
}

/**
 * A device copy the server may not have yet: it goes up after its records, so another phone never
 * has part of it to plan from (sync/engine.ts). Any edit moves updatedAt.
 */
export const isNewDeviceCopy = (p: Program): boolean => isCopiedId(p.id) && p.createdAt === p.updatedAt;

const isLive = (r: { deletedAt?: number }) => r.deletedAt === undefined || r.deletedAt === null;

/**
 * `data` as a new program. `serverLogs`: the server's logs of the same program. A set logged on
 * both sides was done once, so the copy's log is a copy of the server's current one, even when
 * they were logged apart.
 */
export function deviceCopy(data: ProgramExport, serverLogs: readonly SetLog[], opts: { newId: () => ID; now: number }): ImportRecords {
  const bySet = new Map<ID, SetLog>();
  for (const l of serverLogs) {
    const b = bySet.get(l.setPlanId);
    if (isLive(l) && (!b || l.updatedAt > b.updatedAt || (l.updatedAt === b.updatedAt && l.id > b.id))) bySet.set(l.setPlanId, l);
  }
  const twins = new Map(data.setLogs.map((l) => [l.id, bySet.get(l.setPlanId)?.id ?? l.id]));
  const r = remapForImport(data, { now: opts.now, newId: (old) => copiedIdFor(twins.get(old) ?? old, opts.newId()) });
  // An import stamps every record now. Here the times say which of two results for a set is newer.
  const timed = <T extends { updatedAt: number }>(rows: T[], from: readonly { updatedAt: number }[] = []): T[] => rows.map((row, i) => ({ ...row, updatedAt: from[i]!.updatedAt }));
  return {
    program: { ...r.program, name: deviceCopyName(r.program.name, opts.now) },
    days: timed(r.days, data.days),
    exercises: timed(r.exercises, data.exercises),
    setPlans: timed(r.setPlans, data.setPlans),
    setLogs: timed(r.setLogs, data.setLogs),
    exerciseNotes: timed(r.exerciseNotes, data.exerciseNotes),
    noteReplies: timed(r.noteReplies, data.noteReplies),
    workouts: timed(r.workouts, data.workouts),
  };
}
