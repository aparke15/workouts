import { useEffect, useState } from 'react';
import { ratingsLine } from '../../domain/checkIns';
import { OVERVIEW_WEEKS, flagText, sinceLabel, sortNeedsAttention, type ClientSummary } from '../../domain/clients';
import { clientOverview, clientSpaces, switchSpace, type ClientOverview } from '../../sync/runner';
import { getSyncStatus, useSyncStatus, type SpaceInfo } from '../../sync/status';
import { Button, Empty, Header, Segmented } from '../components/ui';
import { cx } from '../format';
import { go } from '../router';
import { showToast } from '../toast';

/*
 * A trainer's clients at a glance: when each last trained, days trained over the last four weeks,
 * last week's planned days done, their current programs, and flags for what needs attention
 * (domain/clients.ts). Read from each client's space; tapping one opens it.
 *
 * Cards are shown as they arrive, but one you can tap never moves. By name, every client is listed
 * at once and the cards fill in from the top down: a card that's still loading can't be tapped, and
 * only those below the last filled one shift. The other two orders depend on what's in the cards,
 * so their list is shown once all are in.
 */

type Sort = 'name' | 'quiet' | 'attention';

interface Load {
  /** Whose clients these are. */
  account?: string;
  spaces: SpaceInfo[];
  cards: ReadonlyMap<string, ClientOverview>;
}

/**
 * Cards that arrive within this of each other are drawn together: drawing the list again for each
 * one made a long list noticeably slower to load.
 */
const DRAW_EVERY_MS = 200;

const idsOf = (spaces: SpaceInfo[]) => spaces.map((x) => x.id).sort().join(',');

export default function ClientsScreen() {
  const s = useSyncStatus();
  // undefined: finding out who the clients are. null: that failed.
  const [loaded, setLoad] = useState<Load | null | undefined>(undefined);
  const [sort, setSort] = useState<Sort>('name');
  const [opening, setOpening] = useState<string>();
  const [now, setNow] = useState(() => Date.now());
  const account = s.accountId;
  // Another account's clients aren't drawn, even for the moment before they're read again.
  const load = loaded && loaded.account !== account ? undefined : loaded;

  useEffect(() => {
    const gone = new AbortController();
    let arrived: ClientOverview[] = [];
    let timer: ReturnType<typeof setTimeout> | undefined;
    const draw = () => {
      clearTimeout(timer);
      timer = undefined;
      const batch = arrived;
      arrived = [];
      if (!gone.signal.aborted && batch.length) setLoad((l) => l && { ...l, cards: new Map([...l.cards, ...batch.map((c) => [c.space.id, c] as const)]) });
    };
    setLoad(undefined);
    clientOverview(
      now,
      {
        clients: (spaces) => !gone.signal.aborted && setLoad({ account: getSyncStatus().accountId, spaces, cards: new Map() }),
        card: (c) => {
          arrived.push(c);
          timer ??= setTimeout(draw, DRAW_EVERY_MS);
        },
      },
      gone.signal,
    ).then(draw, () => !gone.signal.aborted && setLoad(null));
    return () => {
      gone.abort();
      clearTimeout(timer);
    };
  }, [now, account]);

  // A sync that finds other clients than the ones listed here reads them all again.
  const known = idsOf(clientSpaces());
  const listed = load && idsOf(load.spaces);
  useEffect(() => {
    if (typeof listed === 'string' && listed !== known) setNow(Date.now());
  }, [known, listed]);

  const open = async (space: SpaceInfo) => {
    setOpening(space.id);
    try {
      await switchSpace(space);
      go({ name: 'today' });
    } catch (e) {
      showToast(e instanceof Error ? e.message : String(e));
      setOpening(undefined);
    }
  };

  const byName = [...(load?.spaces ?? [])].sort((a, b) => a.name.localeCompare(b.name));
  // The cards that are in, by name.
  const rows = byName.flatMap((x) => load?.cards.get(x.id) ?? []);
  const complete = !!load && rows.length === byName.length;
  // By name, a card shows once every one above it has, so filling it in moves nothing you can tap.
  const firstWaiting = byName.findIndex((x) => !load?.cards.has(x.id));
  const shown = firstWaiting < 0 ? rows : rows.slice(0, firstWaiting);
  // Clients who haven't joined have nothing to flag.
  const counted = (r: ClientOverview) => (r.space.members < 2 ? undefined : r.summary);
  const list: { space: SpaceInfo; row?: ClientOverview }[] =
    sort === 'name'
      ? byName.map((space, i) => ({ space, row: shown[i] }))
      : (sort === 'attention'
          ? sortNeedsAttention(rows.map((r) => ({ name: r.space.name, summary: counted(r), r }))).map((x) => x.r)
          : [...rows].sort((a, b) => (a.summary?.lastTrained ?? 0) - (b.summary?.lastTrained ?? 0) || a.space.name.localeCompare(b.space.name))
        ).map((r) => ({ space: r.space, row: r }));

  return (
    <>
      <Header
        title="clients"
        back={{ name: 'today' }}
        sub={load ? `${load.spaces.length} client${load.spaces.length === 1 ? '' : 's'}` : undefined}
        right={
          <Button size="sm" variant="ghost" label="refresh" disabled={load !== null && !complete} onClick={() => setNow(Date.now())}>
            ↻
          </Button>
        }
      />
      <main className="flex flex-col gap-3 p-4">
        {s.accountType !== 'trainer' ? (
          <Empty>this is for trainer accounts.</Empty>
        ) : load === undefined ? (
          <p className="text-dim" aria-live="polite">
            loading your clients…
          </p>
        ) : load === null ? (
          <Empty>couldn't load your clients. check your connection.</Empty>
        ) : load.spaces.length === 0 ? (
          <Empty>no clients yet. add one from the switch menu on the workout tab.</Empty>
        ) : (
          <>
            <Segmented<Sort>
              label="sort clients"
              value={sort}
              onChange={setSort}
              options={[
                { value: 'name', label: 'by name' },
                { value: 'quiet', label: 'quietest' },
                { value: 'attention', label: 'needs attention' },
              ]}
            />
            {sort !== 'name' && !complete ? (
              <p className="text-dim" aria-live="polite">
                loading your clients… {rows.length} of {load.spaces.length}
              </p>
            ) : (
              <ul aria-label="clients" className="grid gap-3 md:grid-cols-2 lg:grid-cols-3">
                {list.map(({ space, row }) => (
                  <li key={space.id}>
                    <ClientCard
                      space={space}
                      row={row}
                      now={now}
                      current={space.id === s.space?.id}
                      busy={opening !== undefined}
                      opening={opening === space.id}
                      onOpen={() => void open(space)}
                    />
                  </li>
                ))}
              </ul>
            )}
          </>
        )}
      </main>
    </>
  );
}

/** One client's card; without `row` it's still loading, and can't be tapped. */
function ClientCard({ space, row, now, current, busy, opening, onOpen }: { space: SpaceInfo; row?: ClientOverview; now: number; current: boolean; busy: boolean; opening: boolean; onOpen: () => void }) {
  const summary = row?.summary;
  const waiting = space.members < 2;
  const status = !row
    ? 'loading…'
    : waiting
      ? "hasn't joined yet"
      : !summary
        ? "couldn't load"
        : summary.lastTrained !== undefined
          ? `last trained ${sinceLabel(summary.lastTrained, now)}`
          : `nothing logged in ${OVERVIEW_WEEKS} weeks`;
  const flags = summary && !waiting ? summary.flags.map(flagText) : [];
  const lastWeek = summary && !waiting ? summary.lastWeek : undefined;
  const checkIn = summary && !waiting ? row?.checkIn : undefined;
  const checkInText =
    checkIn === undefined
      ? undefined
      : checkIn === 'not shared'
        ? "doesn't share check-ins"
        : checkIn === 'none'
          ? 'no check-in this week'
          : `${checkIn.thisWeek ? 'check-in' : 'last week'}: ${[ratingsLine(checkIn.c), checkIn.c.text?.trim()].filter(Boolean).join(' · ')}`;
  const said = [status, lastWeek && `last week ${lastWeek.done} of ${lastWeek.planned} planned days, by your time`, checkInText, ...flags].filter(Boolean).join('. ');
  return (
    <button
      type="button"
      disabled={busy || !row}
      onClick={onOpen}
      aria-label={row ? `${space.name}: ${said}. open` : `${space.name}, loading`}
      className={cx('flex h-full w-full flex-col gap-3 rounded-2xl border bg-panel p-4 text-left disabled:opacity-60', current ? 'border-ink' : 'border-line')}
    >
      <span className="flex items-baseline gap-2">
        <span className="min-w-0 flex-1 truncate text-lg font-bold">{space.name}</span>
        {current && <span className="text-xs font-semibold uppercase tracking-wide text-dim">showing</span>}
        <span className="text-2xl leading-none text-dim">{opening ? '…' : '›'}</span>
      </span>
      <span className={cx('text-sm', row && (waiting || !summary) ? 'text-miss' : 'text-dim')}>{status}</span>
      {summary && !waiting && (
        <>
          <Weeks weeks={summary.weeks} />
          {lastWeek && (
            <span className="text-sm">
              last week <span className="font-semibold tabular-nums">{lastWeek.done}/{lastWeek.planned}</span> <span className="text-dim">planned days</span>
            </span>
          )}
          {checkIn !== undefined &&
            (typeof checkIn === 'string' ? (
              <span className="text-sm text-dim">{checkInText}</span>
            ) : (
              <span className="flex flex-col gap-0.5 text-sm">
                <span>
                  <span className="text-dim">{checkIn.thisWeek ? 'check-in' : 'last week'}: </span>
                  <span className="font-semibold">{ratingsLine(checkIn.c) || 'no ratings'}</span>
                </span>
                {checkIn.c.text?.trim() && <span className="line-clamp-2 whitespace-pre-wrap text-dim">{checkIn.c.text.trim()}</span>}
              </span>
            ))}
          {flags.length > 0 && (
            <span className="flex flex-wrap gap-1.5">
              {flags.map((f) => (
                <span key={f} className="max-w-full rounded-full border border-miss px-2.5 py-0.5 text-xs font-semibold text-miss">
                  {f}
                </span>
              ))}
            </span>
          )}
          <span className="flex flex-wrap gap-1.5">
            {summary.active.length === 0 ? (
              <span className="text-sm text-dim">no current program</span>
            ) : (
              summary.active.map((a) => (
                <span key={a.type} className="max-w-full truncate rounded-full border border-line px-2.5 py-0.5 text-xs font-semibold">
                  <span className="text-dim">{a.type} · </span>
                  {a.name}
                </span>
              ))
            )}
          </span>
        </>
      )}
    </button>
  );
}

/** Days trained in each of the last few weeks: a small bar per week, with its number. */
function Weeks({ weeks }: { weeks: ClientSummary['weeks'] }) {
  const label = weeks.map((n, i) => `${i === weeks.length - 1 ? 'this week' : `${weeks.length - 1 - i} week${weeks.length - 1 - i === 1 ? '' : 's'} ago`} ${n}`).join(', ');
  return (
    <span className="flex items-end gap-3" role="img" aria-label={`days trained: ${label}`}>
      {weeks.map((n, i) => (
        <span key={i} className="flex flex-1 flex-col items-center gap-1">
          <span className="flex h-10 w-full items-end rounded-md bg-raised">
            <span className={cx('w-full rounded-md', i === weeks.length - 1 ? 'bg-hit' : 'bg-dim')} style={{ height: `${(Math.min(n, 7) / 7) * 100}%` }} />
          </span>
          <span className="text-xs tabular-nums text-dim">
            {n}
            <span className="sr-only"> days</span>
          </span>
        </span>
      ))}
      <span className="shrink-0 self-start text-xs text-dim">
        days a week,
        <br />
        last {weeks.length}
      </span>
    </span>
  );
}
