import { LIMITS } from './checks';
import type { Program } from './types';

/*
 * A trainer's program library is tagged ("hypertrophy", "beginner"): a program can have several
 * tags, and the programs screen filters by one. Tags are the trainer's own; assigning a program
 * leaves them behind (domain/programCopy.ts).
 */

/** A tag as stored: trimmed, lowercase, inner spaces collapsed, at most LIMITS.tag long. Empty: not a tag. */
export const cleanTag = (s: string): string => s.trim().toLowerCase().replace(/\s+/g, ' ').slice(0, LIMITS.tag).trim();

/** A program's tags, cleaned, without repeats, at most LIMITS.tags. */
export function cleanTags(list: readonly string[]): string[] {
  const out: string[] = [];
  for (const t of list.map(cleanTag)) if (t && !out.includes(t)) out.push(t);
  return out.slice(0, LIMITS.tags);
}

export interface TagCount {
  tag: string;
  count: number;
}

/** Every tag used on these programs (deleted ones aside), with how many use it, by name. */
export function allTags(programs: readonly Program[]): TagCount[] {
  const counts = new Map<string, number>();
  for (const p of programs) if (p.deletedAt === undefined) for (const t of new Set(p.tags ?? [])) counts.set(t, (counts.get(t) ?? 0) + 1);
  return [...counts].map(([tag, count]) => ({ tag, count })).sort((a, b) => a.tag.localeCompare(b.tag));
}

/** Whether a program shows under this tag filter (undefined: every program). */
export const hasTag = (p: Program, tag: string | undefined): boolean => tag === undefined || (p.tags ?? []).includes(tag);
