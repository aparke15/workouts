import { spaceLabel, useSyncStatus } from '../../sync/status';
import { Header } from './ui';
import { SpaceChip } from './Spaces';
import { SyncBadge } from './SyncBadge';

/**
 * In place of a screen that shows the space's records while the shown space is still coming
 * down for the first time (SPACE_LOADING in db.ts): part of it would show as empty, or on the
 * wrong week, and nothing in it can be changed yet.
 */
export function SpaceLoading() {
  const s = useSyncStatus();
  const stopped = s.phase === 'offline' || s.phase === 'error';
  return (
    <>
      <Header title="loading" sub={<SpaceChip />} right={<SyncBadge />} />
      <main className="flex flex-col gap-5 p-4">
        <section aria-label="loading space" aria-busy={!stopped} className="flex flex-col gap-2 rounded-2xl border border-dashed border-line p-6 text-center">
          <div className="text-lg font-bold">loading {s.space ? spaceLabel(s.space) : 'this space'}…</div>
          {stopped ? (
            <>
              <div>it stopped partway. loading carries on when you're back online.</div>
              {s.phase === 'error' && <div className="text-sm text-dim">{s.message}</div>}
            </>
          ) : (
            <div className="text-dim">its programs and logs show here once they're all on this phone.</div>
          )}
        </section>
      </main>
    </>
  );
}
