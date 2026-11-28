import { strFromU8, unzipSync } from 'fflate';

export type Cell = string | number | null;

export interface Sheet {
  name: string;
  /** rows[r][c], 0-based. Missing cells are null. Merged cells only have a value in their top-left cell. */
  rows: Cell[][];
}

/** "AB12" → [11, 27] (0-based row, col). */
export function parseRef(ref: string): [number, number] {
  const m = /^([A-Z]+)(\d+)$/.exec(ref);
  if (!m || !m[1] || !m[2]) throw new Error(`bad cell ref ${ref}`);
  let col = 0;
  for (const ch of m[1]) col = col * 26 + (ch.charCodeAt(0) - 64);
  return [Number(m[2]) - 1, col - 1];
}

const xml = (s: string): Document => new DOMParser().parseFromString(s, 'application/xml');
const text = (el: Element | null | undefined): string => (el ? Array.from(el.getElementsByTagName('t')).map((t) => t.textContent ?? '').join('') : '');

/**
 * Minimal .xlsx reader: cell values only (cached results for formulas), no styles.
 * Browser-only (uses DOMParser).
 */
export function readXlsx(data: Uint8Array): Sheet[] {
  const files = unzipSync(data);
  const get = (path: string): string | undefined => {
    const f = files[path];
    return f ? strFromU8(f) : undefined;
  };
  const wb = get('xl/workbook.xml');
  if (!wb) throw new Error('not an .xlsx file');

  const shared = Array.from(xml(get('xl/sharedStrings.xml') ?? '<sst/>').getElementsByTagName('si')).map((si) => text(si));
  const rels = new Map(
    Array.from(xml(get('xl/_rels/workbook.xml.rels') ?? '<Relationships/>').getElementsByTagName('Relationship')).map((r) => [
      r.getAttribute('Id') ?? '',
      r.getAttribute('Target') ?? '',
    ]),
  );

  return Array.from(xml(wb).getElementsByTagName('sheet')).map((s) => {
    const rid = s.getAttribute('r:id') ?? '';
    const target = (rels.get(rid) ?? '').replace(/^\/?xl\//, '');
    const doc = xml(get(`xl/${target}`) ?? '<worksheet/>');
    const rows: Cell[][] = [];
    for (const c of Array.from(doc.getElementsByTagName('c'))) {
      const ref = c.getAttribute('r');
      if (!ref) continue;
      const [r, col] = parseRef(ref);
      const type = c.getAttribute('t');
      const v = c.getElementsByTagName('v')[0]?.textContent ?? null;
      let value: Cell = null;
      if (type === 's') value = v === null ? null : (shared[Number(v)] ?? null);
      else if (type === 'inlineStr') value = text(c.getElementsByTagName('is')[0]);
      else if (type === 'str' || type === 'e') value = v;
      else if (type === 'b') value = v === '1' ? 'TRUE' : 'FALSE';
      else if (v !== null && v !== '') value = Number(v);
      if (value === null || value === '') continue;
      const row = (rows[r] ??= []);
      row[col] = value;
    }
    // Fill holes so every row is dense. Array.from, not rows.map: map skips holes and would yield NaN.
    const width = Math.max(0, ...Array.from(rows, (r) => r?.length ?? 0));
    const dense = Array.from({ length: rows.length }, (_, i) => Array.from({ length: width }, (_, j) => rows[i]?.[j] ?? null));
    return { name: s.getAttribute('name') ?? 'sheet', rows: dense };
  });
}
