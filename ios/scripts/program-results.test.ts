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
import { perSideOf } from '../../src/domain/perSide';
import { judgedAgainstGoal } from '../../src/domain/setTypes';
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

it.skipIf(!dir)('checks counting differences and conversions against web rules and independent copies', async () => {
  const input = backup('side-input').spaces[0]!.records;
  for (const kind of RECORD_KINDS) await db.recordTable(kind).bulkPut(input[kind] ?? []);
  const full = await mustLoad('block');
  const repeat = await recommendationsFor('block', 'block');
  const saved = await recommendationsFor('routine', 'block');
  // Pin what the current web repository does without a counting check.
  expect(saved.find(r => r.exercise.id === 'target')!.rec.weight).toBe(42.5);
  expect(repeat.find(r => r.exercise.id === 'hands')!.rec.weight).toBe(42.5);

  // Use the real web per-side resolver, history converter and recommender
  // on the input rows. No native result is used to build either web draft.
  function review({ exercise }: ExerciseRecommendation) {
    const target = perSideOf(exercise);
    const sameName = full.exercises.filter(e => normalizeName(e.name) === normalizeName(exercise.name));
    const compatible = sameName.filter(e => {
      const side = perSideOf(e);
      return !!side.weight === !!target.weight && !!side.amount === !!target.amount;
    });
    const eligible = full.logs.filter(l => l.done && judgedAgainstGoal(l.type) &&
      l.actualWeight !== undefined && l.actualWeight > 0 && l.actualReps !== undefined);
    const sets = eligible.flatMap(l => {
      const source = compatible.find(e => e.id === l.exerciseId);
      if (!source) return [];
      const weight = weightIn(l.actualWeight!, source.progression.unit, exercise.progression.unit);
      return weight > 0 ? [{ week: l.week, weight, reps: l.actualReps, done: true, type: l.type,
        converted: source.progression.unit !== exercise.progression.unit }] : [];
    });
    const rec = recommendStartWeight(sets, parseRepRange(exercise.repRange), exercise.progression.increment);
    const week = Math.max(...sets.map(s => s.week));
    const converted = rec.kind !== 'none' && sets.some(s => s.week === week && s.converted);
    const differences = (['weight', 'amount'] as const).filter(key =>
      sameName.some(e => !!perSideOf(e)[key] !== !!target[key] && eligible.some(l => l.exerciseId === e.id)));
    return { exercise, rec, matched: compatible[0], converted, excluded: differences.length === 2 ? 'both' : differences[0] };
  }
  type Reviewed = ExerciseRecommendation & { converted?: boolean; excluded?: string };
  const observed = ({ exercise, rec, matched, converted, excluded }: Reviewed) =>
    [exercise.id, rec, matched?.id, !!converted, excluded];
  const native = read('side-review');
  const same = repeat.map(review);
  const template = saved.map(review);
  expect(native.repeat.map(observed)).toEqual(same.map(observed));
  expect(native.saved.map(observed)).toEqual(template.map(observed));
  await copyProgram('block', { name: 'Repeat counting', draft: true, isTemplate: false, startWeights: starts(same) });
  await copyProgram('routine', { name: 'Edited counting', draft: true, isTemplate: false,
    startWeights: { ...starts(template), pairTotal: undefined, each: 9 } });
  const web = JSON.parse(JSON.stringify(await phoneSnapshot(db)));
  const file = backup('side-drafts');
  for (const name of ['Repeat counting', 'Edited counting']) expect(draft(file, name)).toEqual(draft(web, name));
});
