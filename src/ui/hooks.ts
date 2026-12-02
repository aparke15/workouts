import { useLiveQuery } from 'dexie-react-hooks';
import { getActiveProgramId, listPrograms, loadProgram, type FullProgram, type ProgramEntry } from '../db/repo';

/** undefined while loading, null when there is none. */
export function useActiveProgramId(): string | null | undefined {
  return useLiveQuery(async () => (await getActiveProgramId()) ?? null, []);
}

/** Every program in this space with where it stands (active, up next, inactive, ended). */
export function usePrograms(): ProgramEntry[] | undefined {
  return useLiveQuery(listPrograms, []);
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
