import { useLiveQuery } from 'dexie-react-hooks';
import { db, ACTIVE_PROGRAM } from '../db/db';
import { loadProgram, type FullProgram } from '../db/repo';

/** undefined while loading, null when there is none. */
export function useActiveProgramId(): string | null | undefined {
  return useLiveQuery(async () => (await db.settings.get(ACTIVE_PROGRAM))?.value ?? null, []);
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
