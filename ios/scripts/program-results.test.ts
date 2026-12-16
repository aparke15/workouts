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
import { weightIn } from '../../src/domain/history';
import { normalizeName, recommendStartWeight } from '../../src/domain/recommend';
import { parseRepRange } from '../../src/domain/repRange';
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

it.skipIf(!dir)('compares repeat and template recommendations and both independently generated drafts', async () => {
  const full = await mustLoad('p');
  const repeat = await recommendationsFor('p', 'p');
  const saved = await recommendationsFor('t', 'p');
  const compact = ({ exercise, rec, matched }: ExerciseRecommendation) => [exercise.id, matched?.id, rec];
  expect(read('results').repeat.map(compact)).toEqual(repeat.map(compact));
  // recommendationsFor currently compares raw numbers across units.
  // Exercise the web history converter and recommender together for iPhone.
  expect(saved.map(r => r.rec.weight)).toEqual([102.5, 52.5, 17.5]);
  const converted = saved.map(row => {
    const ex = row.exercise;
    const matches = full.exercises.filter(e => normalizeName(e.name) === normalizeName(ex.name));
    const sets = full.logs.flatMap(l => {
      const from = matches.find(e => e.id === l.exerciseId);
      if (!from) return [];
      const weight = l.actualWeight === undefined ? undefined :
        weightIn(l.actualWeight, from.progression.unit, ex.progression.unit);
      return [{ done: l.done, type: l.type, reps: l.actualReps, weight, week: l.week }];
    });
    return { ...row, rec: recommendStartWeight(sets, parseRepRange(ex.repRange), ex.progression.increment) };
  });
  expect(read('template').map(compact)).toEqual(converted.map(compact));
  await copyProgram('p', { name: 'Repeat', draft: true, isTemplate: false,
    startWeights: { ...starts(repeat), press: 0, clear: undefined } });
  await copyProgram('t', { name: 'From template', draft: true, isTemplate: false,
    startWeights: { ...starts(converted), t1: 33 } });
  const web = JSON.parse(JSON.stringify(await phoneSnapshot(db)));
  const native = backup('drafts');
  for (const name of ['Repeat', 'From template']) expect(draft(native, name)).toEqual(draft(web, name));
});
