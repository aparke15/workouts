import { db, now } from './db';
import { tx } from './repo';
import { showToast } from '../ui/toast';

type TableName = 'programs' | 'days' | 'exercises' | 'setPlans' | 'setLogs' | 'workouts' | 'programStates' | 'bodyEntries' | 'accountSettings' | 'timers' | 'settings';
const TABLES: TableName[] = ['programs', 'days', 'exercises', 'setPlans', 'setLogs', 'workouts', 'programStates', 'bodyEntries', 'accountSettings', 'timers', 'settings'];

type Row = { [k: string]: unknown };
type Dump = Record<TableName, Map<string, Row>>;

const keyOf = (t: TableName, r: Row): string => String(t === 'settings' ? r['key'] : r['id']);

/** Sync bookkeeping that is not part of what the action changed. */
const content = (r: Row): string => {
  const { dirty: _dirty, ...rest } = r;
  return JSON.stringify(rest);
};

async function dump(): Promise<Dump> {
  const out = {} as Dump;
  for (const t of TABLES) {
    const rows = (await db.table(t).toArray()) as Row[];
    out[t] = new Map(rows.map((r) => [keyOf(t, r), r]));
  }
  return out;
}

/**
 * Runs a destructive action and shows a 5s toast that can undo it.
 * Undo only reverts the rows the action changed, so anything logged in the meantime survives.
 * Synced records are reverted as new edits (fresh `updatedAt`, soft deletes) so the undo
 * reaches other devices instead of losing to the action under last-write-wins.
 */
export async function undoable(label: string, action: () => Promise<void>): Promise<void> {
  let before: Dump | undefined;
  let after: Dump | undefined;
  await tx(async () => {
    before = await dump();
    await action();
    after = await dump();
  });
  if (!before || !after) return;
  const b = before;
  const a = after;
  showToast(label, async () => {
    await tx(async () => {
      const t = now();
      for (const name of TABLES) {
        const table = db.table(name);
        const synced = name !== 'settings';
        for (const [k, row] of a[name]) {
          const prev = b[name].get(k);
          if (!prev) {
            if (synced) await table.update(k, { deletedAt: t, updatedAt: t });
            else await table.delete(k);
          } else if (content(prev) !== content(row)) {
            const { dirty: _dirty, ...restored } = prev;
            await table.put(synced ? { ...restored, updatedAt: t } : restored);
          }
        }
        for (const [k, prev] of b[name]) {
          if (a[name].has(k)) continue;
          const { dirty: _dirty, ...restored } = prev;
          await table.put(synced ? { ...restored, updatedAt: t } : restored);
        }
      }
    });
  });
}
