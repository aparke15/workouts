import { useEffect, useMemo, useSyncExternalStore } from 'react';
import { useLiveQuery } from 'dexie-react-hooks';
import { db, type Loading } from '../db/db';
import { getAccountSettings, type Settings } from '../db/account';
import { getActiveProgramId, getActivePrograms, listPrograms, loadProgram, type FullProgram, type ProgramEntry } from '../db/repo';

/**
 * The shown space's first load, if one is under way (Loading in db.ts), as this tab and any
 * other see it. This tab's own copy changes ahead of the records (see LiftDB.holdLoading); the
 * setting itself shows another tab's switch, and brings this tab's copy up to date.
 */
export function useLoading(): Loading | undefined {
  const here = useSyncExternalStore(
    (l) => db.onLoadingChange(l),
    () => db.loading,
  );
  const stored = useLiveQuery(async () => {
    const l = await db.loadingNow();
    return l ? JSON.stringify(l) : null;
  }, []);
  useEffect(() => {
    if (stored !== undefined) void db.readLoading();
  }, [stored]);
  return useMemo(() => here ?? (stored ? (JSON.parse(stored) as Loading) : undefined), [here, stored]);
}

/**
 * Whether the shown space is still coming down for the first time with nothing of it usable
 * yet: screens that show its records say so instead.
 */
export function useSpaceLoading(): boolean {
  const l = useLoading();
  return l !== undefined && l.open === undefined;
}

/** undefined while loading, null when there is none. */
export function useActiveProgramId(): string | null | undefined {
  return useLiveQuery(async () => (await getActiveProgramId()) ?? null, []);
}

/** This account's settings (unit, calendar mark, workout view), defaults filled in. */
export function useAccountSettings(): Settings | undefined {
  return useLiveQuery(getAccountSettings, []);
}

/** Every program in this space with where it stands (active, up next, inactive, ended). */
export function usePrograms(): ProgramEntry[] | undefined {
  return useLiveQuery(listPrograms, []);
}

/** The active programs, one per type at most, in type order. */
export function useActivePrograms(): ProgramEntry[] | undefined {
  return useLiveQuery(getActivePrograms, []);
}

/** Several programs loaded in full, in the order given (undefined while loading). */
export function useFullPrograms(ids: string[]): FullProgram[] | undefined {
  const key = ids.join(',');
  const res = useLiveQuery(
    async (): Promise<[string, FullProgram[]]> => [key, (await Promise.all(key.split(',').filter(Boolean).map((id) => loadProgram(id)))).filter((p): p is FullProgram => !!p)],
    [key],
  );
  return res && res[0] === key ? res[1] : undefined;
}

/** The program an exercise belongs to. */
export function useProgramOfExercise(exerciseId: string): FullProgram | null | undefined {
  const programId = useLiveQuery(async () => (await db.exercises.get(exerciseId))?.programId ?? null, [exerciseId]);
  return useProgram(programId);
}

/** undefined while loading (or while `id` is), null when missing or `id` is null. */
export function useProgram(id: string | null | undefined): FullProgram | null | undefined {
  // Tag results with the id they were loaded for, so a stale result never shows for a new id.
  const res = useLiveQuery(async (): Promise<[string | null | undefined, FullProgram | null]> => [id, id ? ((await loadProgram(id)) ?? null) : null], [id]);
  return res && res[0] === id ? res[1] : undefined;
}

/** Runs an async action, surfacing errors instead of swallowing them. */
export function run(p: Promise<unknown>): void {
  p.catch((e: unknown) => {
    console.error(e);
    alert(e instanceof Error ? e.message : String(e));
  });
}
