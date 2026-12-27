import { readFileSync, writeFileSync } from 'node:fs';
import { strToU8, unzipSync, zipSync, type Zippable } from 'fflate';
import { expect, it, vi } from 'vitest';
import { latestPerPlan } from '../../src/db/repo';
import { isMarkEmoji } from '../../src/domain/checks';
import { setsCsv } from '../../src/domain/stats';
import { liveTraining } from '../../src/domain/training';
import type { Day, Exercise, Program, SetLog } from '../../src/domain/types';
import { sheetsToProgram } from '../../src/import/sheetProgram';
import { parseRef, type Cell, type Sheet } from '../../src/import/xlsx';

/*
 * Web answers for the iPhone file formats and account settings (#121, item 4). The Swift
 * tests in FilesSettingsTests.swift read the committed cases and check the native reader,
 * converter, CSV writer and calendar mark validator against them. With WRITE_FILES_CASES=1
 * this writes the cases; otherwise it fails when a committed file differs.
 *
 * The spreadsheets are synthetic. xlsx.ts needs a browser DOMParser, so the expected cells
 * below model its rules in Node (see cellValue). ios/VisualTests/training.web.ts also runs
 * the same workbook through readXlsx and sheetsToProgram in the browser.
 */

const WRITE = process.env['WRITE_FILES_CASES'] === '1';
const DIR = 'ios/WorkoutKit/Tests/WorkoutDomainTests/LibraryCases/';

// ---------- spreadsheets ----------

/** A raw <c> element: a reference, an optional type and either a <v> or an inline string. */
interface RawCell {
  r?: string;
  t?: string;
  v?: string | null;
  inline?: string[];
}

const esc = (s: string) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');

/** Shared strings, by index. A string array is a rich text run per element. */
type Shared = (string | string[])[];

function sharedXml(shared: Shared): string {
  const items = shared.map((s) =>
    Array.isArray(s) ? `<si>${s.map((run) => `<r><rPr><b/></rPr><t xml:space="preserve">${esc(run)}</t></r>`).join('')}</si>` : `<si><t>${esc(s)}</t></si>`,
  );
  return `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n<sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" count="${shared.length}">${items.join('')}</sst>`;
}

function sheetXml(cells: RawCell[]): string {
  const body = cells
    .map((c) => {
      const attrs = `${c.r === undefined ? '' : ` r="${c.r}"`}${c.t === undefined ? '' : ` t="${c.t}"`}`;
      if (c.inline) return `<c${attrs}><is>${c.inline.map((t) => `<t>${esc(t)}</t>`).join('')}</is></c>`;
      // No <v> at all reads as null; an empty <v></v> reads as ''.
      if (c.v === undefined || c.v === null) return `<c${attrs}/>`;
      return `<c${attrs}><f>A1</f><v>${esc(c.v)}</v></c>`;
    })
    .join('');
  // One <row> wraps everything: the reader goes by each cell's own reference.
  return `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData><row r="1">${body}</row></sheetData></worksheet>`;
}

/** What xlsx.ts makes of one cell (readXlsx, the `let value` branch). null: no cell. */
function cellValue(c: RawCell, shared: string[]): Cell {
  const v = c.v ?? null;
  if (c.t === 's') return v === null ? null : (shared[Number(v)] ?? null);
  if (c.t === 'inlineStr') return (c.inline ?? []).join('');
  if (c.t === 'str' || c.t === 'e') return v;
  if (c.t === 'b') return v === '1' ? 'TRUE' : 'FALSE';
  if (v !== null && v !== '') return Number(v);
  return null;
}

/** The dense grid readXlsx returns: later cells win, empty ones and row 0 references are dropped. */
function grid(cells: RawCell[], shared: Shared): Cell[][] {
  const flat = shared.map((s) => (Array.isArray(s) ? s.join('') : s));
  const rows: Cell[][] = [];
  for (const c of cells) {
    if (!c.r) continue;
    const [r, col] = parseRef(c.r);
    const value = cellValue(c, flat);
    if (value === null || value === '') continue;
    // JS sets a "-1" property here, outside the array's elements.
    if (r < 0) continue;
    (rows[r] ??= [])[col] = value;
  }
  const width = Math.max(0, ...Array.from(rows, (r) => r?.length ?? 0));
  return Array.from({ length: rows.length }, (_, i) => Array.from({ length: width }, (_, j) => rows[i]?.[j] ?? null));
}

interface Tab {
  name: string;
  /** Leading /xl/, a plain relative path, or no worksheet in the package at all. */
  target: string;
  cells?: RawCell[];
}

function workbook(tabs: Tab[], shared: Shared, stored: string[] = []): Uint8Array {
  const sheets = tabs.map((t, i) => `<sheet name="${esc(t.name)}" sheetId="${i + 1}" r:id="rId${i + 1}"/>`).join('');
  const rels = tabs
    .map((t, i) => `<Relationship Id="rId${i + 1}" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="${t.target}"/>`)
    .join('');
  const files: Zippable = {
    '[Content_Types].xml': strToU8('<?xml version="1.0" encoding="UTF-8"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"/>'),
    'xl/workbook.xml': strToU8(
      `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets>${sheets}</sheets></workbook>`,
    ),
    'xl/_rels/workbook.xml.rels': strToU8(`<?xml version="1.0" encoding="UTF-8"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">${rels}</Relationships>`),
    'xl/sharedStrings.xml': strToU8(sharedXml(shared)),
  };
  for (const t of tabs) {
    if (!t.cells) continue;
    const path = 'xl/' + t.target.replace(/^\/?xl\//, '');
    files[path] = [strToU8(sheetXml(t.cells)), { level: stored.includes(path) ? 0 : 6 }];
  }
  // A fixed modification time keeps the committed bytes stable.
  return zipSync(files, { mtime: new Date(2026, 0, 1) });
}

/** A strength tab in the training sheet's layout (the same synthetic data as sheetProgram.test.ts). */
function strengthCells(shared: Shared): RawCell[] {
  const s = (text: string): RawCell => {
    let i = shared.indexOf(text);
    if (i < 0) i = shared.push(text) - 1;
    return { t: 's', v: String(i) };
  };
  const text = (r: string, value: string) => ({ ...s(value), r });
  const n = (r: string, value: number) => ({ r, v: String(value) });
  return [
    text('B1', 'goal'), text('D1', 'week 1'), text('H1', 'Week 2'),
    text('E2', 'weight'), text('I2', 'weight'),
    text('B3', 'sets'), text('C3', 'reps/time'), text('D3', 'set'), text('E3', 'goal'), text('F3', 'actual'), text('G3', 'reps/time'),
    text('H3', 'SET'), text('I3', 'goal'), text('J3', 'actual'), text('K3', 'Reps'),
    text('A4', 'Goblet Squat'), n('B4', 2), text('C4', '8-12'),
    n('D4', 1), n('E4', 30), n('F4', 35), n('G4', 12), n('H4', 1), n('J4', 40), n('K4', 10),
    n('D5', 2), n('E5', 30), n('F5', 35), n('G5', 11), n('H5', 2),
    text('A6', 'Side Plank'), n('B6', 2), text('C6', '20s-30s'),
    n('D6', 1), text('E6', 'x'), text('F6', 'X'), n('G6', 25), n('H6', 1), text('I6', 'x'), text('J6', 'x'),
    n('D7', 2), text('E7', 'x'), text('F7', 'x'), n('G7', 30), n('H7', 2), text('I7', 'x'), text('J7', 'x'),
    text('A8', 'Back Extension'), n('B8', 2), text('C8', '12-20'),
    n('D8', 1), n('G8', 15), n('H8', 1),
    n('D9', 2), n('G9', 14), n('H9', 2),
    // Inline text, a half-kilo goal, "10 ea" reps and a decimal-comma-free weight in text.
    { r: 'A10', t: 'inlineStr', inline: ['Cu', 'rl'] }, n('B10', 1), text('C10', '8-12'),
    n('D10', 1), n('E10', 10.5), text('F10', '10 ea'), text('G10', '12'), n('H10', 1),
    // Declares three sets but has two rows before the next name.
    text('A11', 'Row'), n('B11', 3),
    n('D11', 1), n('E11', 0), n('F11', 50), n('G11', 8), n('H11', 1), n('I11', 55),
    n('D12', 2), n('E12', -5), n('F12', 50), n('G12', 7), n('H12', 2), n('I12', 55), n('K12', 6),
    text('A13', 'Hollow Hold'), text('C13', '1m'),
    n('D13', 1), text('G13', '1m'), n('H13', 1), text('K13', '45s'),
  ];
}

function circuitCells(shared: Shared): RawCell[] {
  const s = (r: string, text: string): RawCell => {
    let i = shared.indexOf(text);
    if (i < 0) i = shared.push(text) - 1;
    return { r, t: 's', v: String(i) };
  };
  return [
    s('C2', 'week 1'), s('E2', 'week 2'),
    s('C3', 'move'), s('D3', 'rest'), s('E3', 'Move'), s('F3', 'rest'),
    s('B4', 'Jumping Jacks'), s('C4', '30s'), s('D4', '20s'), s('E4', '40s'), s('F4', '15s'),
    s('B5', 'Burpees'), s('C5', 'x'), s('D5', 'x'), s('E5', '40s'), s('F5', '15s'),
    s('B6', 'Mountain climbers'), { r: 'C6', v: '20' }, s('E6', '1m'),
    s('C7', 'repeat x3'), s('E7', 'Repeat x2'),
  ];
}

/** Every cell type and the references readXlsx ignores or drops. */
function oddCells(shared: Shared): RawCell[] {
  const rich = shared.push(['Walk ', 'the dog']) - 1;
  const blank = shared.push('') - 1;
  return [
    { r: 'A1', t: 's', v: String(rich) },
    { r: 'B1', t: 's', v: String(blank) },
    { r: 'C1', t: 's', v: '999' },
    { r: 'D1', t: 's', v: null },
    // Number('') is 0: an empty shared string reference reads the first string.
    { r: 'E1', t: 's', v: '' },
    { r: 'A2', t: 'b', v: '1' },
    { r: 'B2', t: 'b', v: '0' },
    { r: 'C2', t: 'str', v: 'Formula text' },
    { r: 'D2', t: 'e', v: '#N/A' },
    { r: 'A3', v: '1.50' },
    { r: 'B3', v: ' 7 ' },
    { r: 'C3', v: '1e21' },
    { r: 'D3', v: '0.000001' },
    { r: 'E3', v: '1e-7' },
    { r: 'F3', v: '123456789012' },
    { r: 'G3', v: '' },
    { r: 'H3' },
    { v: '5' },
    { r: 'A0', v: '9' },
    { r: 'B4', v: '1' },
    { r: 'B4', v: '2' },
    { r: 'AA5', t: 'inlineStr', inline: ['far ', 'right'] },
  ];
}

const NOW = 1_800_000_000_000;

function sheetCases() {
  const shared: Shared = [];
  const strength = strengthCells(shared);
  const circuit = circuitCells(shared);
  const odd = oddCells(shared);
  const tabs: Tab[] = [
    { name: 'Strength X (Monday-ish)', target: 'worksheets/sheet1.xml', cells: strength },
    { name: 'Cardio Y (Thursday-ish)', target: '/xl/worksheets/sheet2.xml', cells: circuit },
    { name: 'Notes & Odds', target: 'worksheets/sheet3.xml', cells: odd },
    { name: '(Empty)', target: 'worksheets/missing.xml' },
  ];
  const xlsx = workbook(tabs, shared, ['xl/worksheets/sheet2.xml']);
  const sheets: Sheet[] = tabs.map((t) => ({ name: t.name, rows: grid(t.cells ?? [], shared) }));
  let n = 0;
  const program = sheetsToProgram(sheets, { name: 'Synthetic block', now: NOW, newId: () => `id${++n}` });

  const plain = (tab: Tab) => workbook([tab], []);
  const rejected = {
    notZip: Buffer.from('format,liftlog\n').toString('base64'),
    noWorkbook: Buffer.from(zipSync({ 'docProps/app.xml': strToU8('<Properties/>') }, { mtime: new Date(2026, 0, 1) })).toString('base64'),
    badReference: Buffer.from(plain({ name: 'Bad', target: 'worksheets/sheet1.xml', cells: [{ r: 'a1', v: '1' }] })).toString('base64'),
  };
  return { xlsx, sheets, program, rejected, files: Object.keys(unzipSync(xlsx)).sort() };
}

// ---------- CSV ----------

const ZONE = 'America/New_York';
const DAY = 86_400_000;

function csvCase() {
  const base = { createdAt: 1, updatedAt: 1 };
  const program = (id: string, name: string, extra: Partial<Program> = {}): Program => ({ ...base, id, name, weeks: 4, notes: '', isTemplate: false, ...extra });
  const programs: Program[] = [
    program('p', '=Winter, "block"'),
    program('t', 'Template', { isTemplate: true }),
    program('gone', 'Deleted', { deletedAt: 5 }),
    program('one-offs', 'one-offs'),
  ];
  const days: Day[] = [
    { ...base, id: 'd1', programId: 'p', name: 'Lower\nbody', order: 0, type: 'strength' },
    { ...base, id: 'd2', programId: 'p', name: 'Old day', order: 1, type: 'strength', deletedAt: 4 },
    { ...base, id: 'd3', programId: 'one-offs', name: ' Quick ', order: 0, type: 'cardio' },
  ];
  const exercise = (id: string, programId: string, dayId: string, name: string, extra: Partial<Exercise> = {}): Exercise => ({
    ...base, id, programId, dayId, name, order: 0, metric: 'weight_reps', repRange: '8-12', defaultSets: 3,
    progression: { type: 'none', increment: 5, unit: 'lb' }, restSeconds: 90, weekSetCounts: {}, activeFromWeek: 1, ...extra,
  });
  const exercises = [
    exercise('squat', 'p', 'd1', 'Back Squat'),
    exercise('press', 'p', 'd2', '-Press', { progression: { type: 'none', increment: 2.5, unit: 'kg' }, deletedAt: 6 }),
    exercise('plank', 'p', 'd1', 'Plank', { metric: 'time' }),
    exercise('emom', 'one-offs', 'd3', 'EMOM @ home', { metric: 'interval' }),
    exercise('tpl', 't', 'd1', 'Template lift'),
    { id: 'marker', updatedAt: 3, deletedAt: 3 } as unknown as Exercise,
  ];
  const spring = Date.parse('2026-03-08T06:59:00Z'); // 01:59 EST, a minute before the change
  const log = (id: string, exerciseId: string, programId: string, setPlanId: string, date: number, extra: Partial<SetLog> = {}): SetLog => ({
    ...base, id, exerciseId, programId, setPlanId, week: 1, date, done: true, ...extra,
  });
  const logs: SetLog[] = [
    log('a1', 'squat', 'p', 'squat:w1:s1', spring, { actualWeight: 100, actualReps: 10, type: 'warmup' }),
    log('a2', 'squat', 'p', 'squat:w1:s2', spring + 60_000, { actualWeight: 142.5, actualReps: 8, note: 'felt "easy", go up' }),
    // Superseded by a later edit of the same set.
    log('a3', 'squat', 'p', 'squat:w1:s3', spring + 120_000, { actualWeight: 150, actualReps: 3, updatedAt: 2 }),
    log('a4', 'squat', 'p', 'squat:w1:s3', spring + 180_000, { done: false, actualWeight: 150, note: '+knee', type: 'drop', updatedAt: 3 }),
    // Same updatedAt: the greater id wins.
    log('b1', 'squat', 'p', 'squat:w2:s1', spring + DAY, { week: 2, actualWeight: 1, actualReps: 1 }),
    log('b2', 'squat', 'p', 'squat:w2:s1', spring + DAY + 0.75, { week: 2, actualWeight: 2, actualReps: 2, type: 'drop' }),
    log('c1', 'press', 'p', 'press:w1:s1', spring - 3 * DAY, { actualWeight: 60, actualReps: 5, type: 'failure' }),
    log('c2', 'plank', 'p', 'plank:w1:s1', spring + 2 * DAY, { actualTime: 45.5, note: ' padded ' }),
    log('c3', 'emom', 'one-offs', 'emom:w1:s1', Date.parse('2026-11-01T05:30:00Z'), { actualRounds: 6, actualReps: 3, type: 'amrap', note: '@coach\tcheck' }),
    log('c4', 'squat', 'p', 'squat:w3:s1', spring + 4 * DAY, { week: 3, actualWeight: -2.5, actualReps: 0 }),
    log('d1', 'squat', 'p', 'squat:w3:s2', spring + 5 * DAY, { week: 3, actualWeight: 100, actualReps: 5, deletedAt: 9 }),
    log('d2', 'tpl', 't', 'tpl:w1:s1', spring, { actualWeight: 1, actualReps: 1 }),
    log('d3', 'squat', 'gone', 'x:w1:s1', spring, { actualWeight: 1, actualReps: 1 }),
    log('d4', 'marker', 'p', 'marker:w1:s1', spring, { actualReps: 1 }),
    log('d5', 'missing', 'p', 'missing:w1:s1', spring, { actualReps: 1 }),
  ];
  // The Progress screen's input (db/stats.ts loadStatsInput), in IndexedDB key order.
  const live = <T extends { deletedAt?: number }>(rows: T[]) => rows.filter((r) => r.deletedAt === undefined);
  const byId = [...logs].sort((x, y) => (x.id < y.id ? -1 : 1));
  const training = liveTraining(programs, [], byId);
  const csv = setsCsv({ programs: live(programs), days: live(days), exercises, logs: latestPerPlan(training.logs), workouts: [] });
  return { zone: ZONE, programs, days, exercises, logs, csv };
}

// ---------- calendar marks ----------

const MARK_CANDIDATES = [
  '💪', '🔥', '✅', '⭐', '🏋️', '🏃', '🏃‍♀️', '👍🏽', '❤️', '🧘', '🚴‍♂️', '👨‍👩‍👧‍👦',
  '', 'a', 'ok', ' 💪', '💪 ', '💪💪', '1️⃣', '🇺🇸', '#', '©', '☺', '🏋️‍♀️🏋️‍♀️', 'x💪',
];

it('writes or checks the native file format and settings cases', () => {
  vi.stubEnv('TZ', ZONE);
  try {
    expect(new Date(Date.parse('2026-03-08T06:59:00Z')).getHours()).toBe(1);
    const sheet = sheetCases();
    // The three worksheets in the package plus the support files; the fourth tab has none.
    expect(sheet.files).toEqual(['[Content_Types].xml', 'xl/_rels/workbook.xml.rels', 'xl/sharedStrings.xml', 'xl/workbook.xml',
      'xl/worksheets/sheet1.xml', 'xl/worksheets/sheet2.xml', 'xl/worksheets/sheet3.xml']);
    // Spot checks against the web converter, so a regression here is visible without Swift.
    const names = Object.fromEntries(sheet.program.exercises.map((e) => [e.name, e.metric]));
    expect(names).toEqual({
      'goblet squat': 'weight_reps', 'side plank': 'time', 'back extension': 'reps_only', curl: 'weight_reps',
      row: 'weight_reps', 'hollow hold': 'time', 'jumping jacks': 'time', burpees: 'time', 'mountain climbers': 'time',
    });
    expect(sheet.program.days.map((d) => [d.name, d.type, d.notes])).toEqual([
      ['strength x', 'strength', undefined], ['cardio y', 'cardio', undefined],
      ['notes & odds', 'strength', 'walk the dog · goal · true · false · formula text · #n/a · 1.5 · 7 · 1e+21 · 0.000001 · 1e-7 · 123456789012 · 2 · far right'],
      ['(empty)', 'strength', ''],
    ]);
    const cases = {
      sheet: {
        name: 'Synthetic block', now: NOW, xlsx: Buffer.from(sheet.xlsx).toString('base64'),
        sheets: sheet.sheets, program: sheet.program, rejected: sheet.rejected,
      },
      csv: csvCase(),
      marks: MARK_CANDIDATES.map((emoji) => ({ emoji, valid: isMarkEmoji(emoji) })),
    };
    const content = JSON.stringify(cases, null, 1) + '\n';
    const path = DIR + 'files-settings.json';
    if (WRITE) writeFileSync(path, content);
    expect(readFileSync(path, 'utf8')).toEqual(content);
  } finally {
    vi.unstubAllEnvs();
  }
});
