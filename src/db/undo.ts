import { db } from './db';
import { tx } from './repo';
import { showToast } from '../ui/toast';

type TableName = 'programs' | 'days' | 'exercises' | 'setPlans' | 'setLogs' | 'settings';
const TABLES: TableName[] = ['programs', 'days', 'exercises', 'setPlans', 'setLogs', 'settings'];

type Row = { [k: string]: unknown };
type Dump = Record<TableName, Map<string, Row>>;

const keyOf = (t: TableName, r: Row): string => String(t === 'settings' ? r['key'] : r['id']);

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
      for (const t of TABLES) {
        const table = db.table(t);
        for (const [k, row] of a[t]) {
          const prev = b[t].get(k);
          if (!prev) await table.delete(k);
          else if (JSON.stringify(prev) !== JSON.stringify(row)) await table.put(prev);
        }
        for (const [k, prev] of b[t]) if (!a[t].has(k)) await table.put(prev);
      }
    });
  });
}
