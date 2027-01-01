import 'fake-indexeddb/auto';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { createElement } from 'react';
import { renderToStaticMarkup } from 'react-dom/server';
import { beforeAll, expect, it, vi } from 'vitest';
import { db } from '../../src/db/db';
import { copyProgram, mustLoad, recommendationsFor, type ExerciseRecommendation } from '../../src/db/repo';
import { parseBackup, type Backup } from '../../src/domain/backup';
import { RECORD_KINDS, programOf } from '../../src/domain/kinds';
import type { Day, Exercise, Program, SetPlan } from '../../src/domain/types';
import { phoneSnapshot } from '../../src/sync/backup';
import { ProgramResults } from '../../src/ui/screens/ProgramResults';

// Only the Report route uses these. Render the real results component in Node.
vi.mock('../../src/ui/hooks', () => ({}));
vi.mock('../../src/ui/components/ui', () => ({}));

const dir = process.env.RESULT_REPLAY_DIR;
const read = (name: string) => JSON.parse(readFileSync(join(dir!, name + '.json'), 'utf8'));
function backup(name: string): Backup {
  const file: Backup = read(name);
  expect(parseBackup(file, Date.now()).backup).toEqual(file);
  return file;
}

beforeAll(async () => {
  if (!dir) return;
  const input = backup('input').spaces[0]!.records;
  for (const kind of RECORD_KINDS) await db.recordTable(kind).bulkPut(input[kind] ?? []);
});

type Counts = [number, number, number, number, number, number];
type Row = { name: string; counts: Counts; first: number | null; last: number | null };

it.skipIf(!dir)('renders the web report over the same pre-review input rows', async () => {
  const full = await mustLoad('p');
  const html = renderToStaticMarkup(createElement(ProgramResults, { full }));
  const text = (s: string) => s.replace(/<[^>]*>/g, ' ').replace(/\s+/g, ' ').trim();
  const native: { planned: number; total: Counts; rows: Row[] } = read('results');
  const [above, at, below, , warmup, drop] = native.total;
  const done = above + at + below;
  const summary = text(html.split('<ul')[0]!);
  expect(summary).toContain(done + ' of ' + native.planned + ' sets done');
  expect(summary).toContain(Math.round(100 * (above + at) / done) + '% at or above goal');
  expect(summary).toContain(warmup + ' warm-up and ' + drop + ' drop sets not counted');
  const labels = ['above', 'at goal', 'below', 'skipped'];
  labels.forEach((label, i) => expect(summary).toContain(native.total[i] + ' ' + label));
  const rows = Array.from(html.matchAll(/<li [^>]*>(.*?)<\/li>/gs), m => text(m[1]!));
  expect(rows).toHaveLength(native.rows.length);
  native.rows.forEach(({ name, counts, first, last }, i) => {
    const row = rows[i]!;
    expect(row.startsWith(name + ' ')).toBe(true);
    if (first !== null) expect(row).toContain(first + ' → ' + last);
    if (!counts.slice(0, 4).some(Boolean)) expect(row).toContain('not logged yet');
    labels.forEach((label, j) => {
      if (counts[j]) expect(row).toContain(counts[j] + ' ' + label);
      else expect(row).not.toContain(label);
    });
  });
});

// Compare all draft rows by logical slot. IDs and clocks are independent.
function draft(file: Backup, name: string) {
  const records = file.spaces[0]!.records;
  const program = (records.programs as Program[]).find(p => p.name === name)!;
  const { id, createdAt, updatedAt, ...settings } = program;
  expect(settings.draft).toBe(true);
  const days = (records.days as Day[]).filter(d => d.programId === id).sort((a, b) => a.order - b.order);
  const exercises = (records.exercises as Exercise[]).filter(e => e.programId === id).sort((a, b) => a.order - b.order);
  const plans = (records.setPlans as SetPlan[]).filter(p => p.programId === id);
  for (const kind of RECORD_KINDS) {
    if (!['programs', 'days', 'exercises', 'setPlans'].includes(kind))
      expect(records[kind]?.filter(row => programOf(kind, row) === id) ?? []).toEqual([]);
  }
  expect(plans.every(p => exercises.some(e => e.id === p.exerciseId))).toBe(true);
  return {
    settings,
    days: days.map(({ id, programId, createdAt, updatedAt, ...d }) => d),
    exercises: exercises.map(({ id, programId, createdAt, updatedAt, dayId, ...e }) => ({
      ...e, day: days.find(d => d.id === dayId)!.order,
      plans: plans.filter(p => p.exerciseId === id).sort((a, b) => a.week - b.week || a.setNumber - b.setNumber)
        .map(({ id, programId, exerciseId, createdAt, updatedAt, ...p }) => p),
    })),
  };
}

function starts(rows: ExerciseRecommendation[]) {
  return Object.fromEntries(rows.map(({ exercise, rec }) => [exercise.id, rec.weight ?? exercise.startWeight]));
}

/** What the review shows for a lift: the suggestion, and the notes about converted and left-out sets. */
const shown = ({ exercise, rec, matched, converted, excluded }: ExerciseRecommendation) =>
  [exercise.id, matched?.id, rec, !!converted, excluded];

it.skipIf(!dir)('compares repeat and template recommendations and both independently generated drafts', async () => {
  const repeat = await recommendationsFor('p', 'p');
  const saved = await recommendationsFor('t', 'p');
  expect(read('results').repeat.map(shown)).toEqual(repeat.map(shown));
  // 100 lb is 45.5 kg before the 2.5 kg step, and 20 kg is 44 lb before stepping back.
  expect(saved.map(r => [r.rec.weight, r.converted])).toEqual([[48, true], [52.5, undefined], [41.5, true]]);
  expect(read('template').map(shown)).toEqual(saved.map(shown));
  await copyProgram('p', { name: 'Repeat', draft: true, isTemplate: false,
    startWeights: { ...starts(repeat), press: 0, clear: undefined } });
  await copyProgram('t', { name: 'From template', draft: true, isTemplate: false,
    startWeights: { ...starts(saved), t1: 33 } });
  const web = JSON.parse(JSON.stringify(await phoneSnapshot(db)));
  const native = backup('drafts');
  for (const name of ['Repeat', 'From template']) expect(draft(native, name)).toEqual(draft(web, name));
});

it.skipIf(!dir)('compares counting differences, conversions and independent copies', async () => {
  const input = backup('side-input').spaces[0]!.records;
  for (const kind of RECORD_KINDS) await db.recordTable(kind).bulkPut(input[kind] ?? []);
  const repeat = await recommendationsFor('block', 'block');
  const saved = await recommendationsFor('routine', 'block');
  // 40 kg in total says nothing about the weight in each hand.
  expect(saved.find(r => r.exercise.id === 'target')).toMatchObject({ rec: { kind: 'none' }, excluded: 'weight' });
  expect(repeat.find(r => r.exercise.id === 'hands')).toMatchObject({ rec: { kind: 'none' }, excluded: 'weight' });
  const native = read('side-review');
  expect(native.repeat.map(shown)).toEqual(repeat.map(shown));
  expect(native.saved.map(shown)).toEqual(saved.map(shown));
  await copyProgram('block', { name: 'Repeat counting', draft: true, isTemplate: false, startWeights: starts(repeat) });
  await copyProgram('routine', { name: 'Edited counting', draft: true, isTemplate: false,
    startWeights: { ...starts(saved), pairTotal: undefined, each: 9 } });
  const web = JSON.parse(JSON.stringify(await phoneSnapshot(db)));
  const file = backup('side-drafts');
  for (const name of ['Repeat counting', 'Edited counting']) expect(draft(file, name)).toEqual(draft(web, name));
});
