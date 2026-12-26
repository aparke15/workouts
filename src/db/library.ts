import type { HowTo } from '../domain/howto';
import { libraryKey, parseSharedEntry, tidyName, type Equipment, type Muscle, type SharedEntry } from '../domain/library';
import type { LibraryMetric } from '../domain/types';
import { db, getSetting, setSetting } from './db';

/*
 * This phone's copy of the shared exercise library (approved entries and this account's own
 * pending ones), and an outbox of suggestions not yet sent. Both live in settings, so signing
 * out clears them. Sync (runner.refreshLibrary) sends the outbox and refreshes the copy.
 */

const SHARED = 'library.shared';
export const OUTBOX = 'library.outbox';
export const LIBRARY_FETCHED = 'library.fetchedAt';
const MAX_OUTBOX = 50;

export interface Contribution {
  name: string;
  metric: LibraryMetric;
  muscles: Muscle[];
  /** How many of `muscles` are main ones, from the front (see LibraryEntry). */
  mains?: number;
  equipment: Equipment[];
  howto?: HowTo;
}

function parseList<T>(raw: string | undefined, each: (x: unknown) => T | undefined): T[] {
  if (!raw) return [];
  try {
    const v = JSON.parse(raw) as unknown;
    return Array.isArray(v) ? v.map(each).filter((x): x is T => x !== undefined) : [];
  } catch {
    return [];
  }
}

export const readShared = async (): Promise<SharedEntry[]> => parseList(await getSetting(SHARED), parseSharedEntry);

export async function storeShared(entries: SharedEntry[]): Promise<void> {
  // Suggestions still in the outbox stay visible as pending until the server has them.
  const outbox = await readOutbox();
  const have = new Set(entries.map((e) => libraryKey(e.name)));
  const local = outbox.filter((c) => !have.has(libraryKey(c.name))).map(localEntry);
  await setSetting(SHARED, JSON.stringify([...entries, ...local]));
}

const parseContribution = (x: unknown): Contribution | undefined => {
  const e = parseSharedEntry({ ...(x as object), id: 'outbox', status: 'pending' });
  return (
    e && {
      name: e.name,
      metric: e.metric,
      muscles: e.muscles,
      ...(e.mains === undefined ? {} : { mains: e.mains }),
      equipment: e.equipment,
      ...(e.howto ? { howto: e.howto } : {}),
    }
  );
};

export const readOutbox = async (): Promise<Contribution[]> => parseList(await getSetting(OUTBOX), parseContribution);

export async function writeOutbox(items: Contribution[]): Promise<void> {
  if (items.length === 0) await db.settings.delete(OUTBOX);
  else await setSetting(OUTBOX, JSON.stringify(items.slice(-MAX_OUTBOX)));
}

const localEntry = (c: Contribution): SharedEntry => ({ ...c, id: `local:${libraryKey(c.name)}`, status: 'pending', mine: true });

/** Queues a suggestion for the shared library. It shows here right away as pending. */
export async function queueContribution(c: Contribution): Promise<void> {
  const item = parseContribution({ ...c, name: tidyName(c.name) });
  if (!item) return;
  const k = libraryKey(item.name);
  await db.transaction('rw', db.settings, async () => {
    const outbox = (await readOutbox()).filter((x) => libraryKey(x.name) !== k);
    await writeOutbox([...outbox, item]);
    const shared = await readShared();
    if (!shared.some((s) => libraryKey(s.name) === k)) await setSetting(SHARED, JSON.stringify([...shared, localEntry(item)]));
  });
}
