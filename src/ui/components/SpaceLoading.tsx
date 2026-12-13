import { useLiveQuery } from 'dexie-react-hooks';
import { SHOWN_SPACE, getSetting } from '../../db/db';
import { spaceLabel, useSyncStatus, type SpaceInfo } from '../../sync/status';
import { Header } from './ui';
import { SpaceChip } from './Spaces';
import { SyncBadge } from './SyncBadge';

/** The shown space as stored, enough to name it, or undefined. */
async function storedSpaceInfo(): Promise<SpaceInfo | undefined> {
  try {
    const s = JSON.parse((await getSetting(SHOWN_SPACE)) ?? 'null') as SpaceInfo | null;
    return s && typeof s.name === 'string' ? s : undefined;
  } catch {
    return undefined;
  }
}

/**
 * In place of a screen that shows the space's records while the shown space is still coming
 * down for the first time with nothing of it usable (SPACE_LOADING in db.ts), or, on a phone with
 * nothing on it, while which space to show isn't known yet: part of it would show as empty, or on
 * the wrong week, and nothing in it can be changed yet.
 */
export function SpaceLoading() {
  return (
    <>
      <Header title="loading" sub={<SpaceChip />} right={<SyncBadge />} />
      <main className="flex flex-col gap-5 p-4">
        <SpaceLoadingNote />
      </main>
    </>
  );
}

/**
 * That the shown space is loading: on its own (SpaceLoading), or where a screen would otherwise
 * say there's nothing, while the phone's own programs stay usable.
 */
export function SpaceLoadingNote() {
  const s = useSyncStatus();
  // The space as stored: another tab may have switched it.
  const stored = useLiveQuery(() => storedSpaceInfo(), []);
  const space = stored ?? s.space;
  const stopped = s.phase === 'offline' || s.phase === 'error';
  return (
    <section aria-label="loading space" aria-busy={!stopped} className="flex flex-col gap-2 rounded-2xl border border-dashed border-line p-6 text-center">
      <div className="text-lg font-bold">loading {space ? spaceLabel(space) : 'your programs'}…</div>
      {stopped ? (
        <>
          <div>it stopped partway. loading carries on when you're back online.</div>
          {s.phase === 'error' && <div className="text-sm text-dim">{s.message}</div>}
        </>
      ) : (
        <div className="text-dim">its programs and logs show here once they're all on this phone.</div>
      )}
    </section>
  );
}
