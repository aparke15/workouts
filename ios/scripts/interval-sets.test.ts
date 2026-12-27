import 'fake-indexeddb/auto';
import { chromium } from '@playwright/test';
import { build } from 'vite';
import type { Script } from './interval-runner';
import type { RunResult } from '../../src/ui/components/IntervalRunner';
import { readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { expect, it, vi } from 'vitest';
import { db } from '../../src/db/db';
import { exportProgram, importProgram, parseExport, type ProgramExport } from '../../src/db/io';
import { addDay, addExercise, createProgram, logSet } from '../../src/db/repo';
import { actualsFor, goalValues } from '../../src/domain/goals';
import { describeTimer, emomRounds, positionAt, resultKind, timeline, timerSeconds, type IntervalTimer } from '../../src/domain/intervals';
import { defaultRange } from '../../src/domain/library';
import { isValidRecord } from '../../src/domain/validate';
import { blankExercise } from '../../src/ui/screens/ExerciseForm';

// Independent input. No Swift-generated prescriptions or results seed the web runs.
const timers: Record<string, IntervalTimer> = {
  Bike: { repeat: 1, restBetween: 0, blocks: [{ kind: 'tabata', work: 20, rest: 10, rounds: 2 }] },
  Minute: { repeat: 2, restBetween: 10, blocks: [{ kind: 'emom', every: 30, rounds: 3 }] },
  Circuit: { repeat: 1, restBetween: 0, blocks: [{ kind: 'amrap', time: 480 }] },
  Mixed: { repeat: 2, restBetween: 10, blocks: [
    { kind: 'work', time: 45, label: 'Step' }, { kind: 'rest', time: 15 },
    { kind: 'amrap', time: 60 }, { kind: 'rest', time: 30 },
  ] },
};

async function webRuns(scripts: Record<string, Script>) {
  const bundle = await build({
    configFile: false, logLevel: 'error', oxc: { jsx: { development: false } }, define: { 'process.env.NODE_ENV': '"production"' },
    build: { write: false, lib: { entry: 'ios/scripts/interval-runner.tsx', formats: ['iife'], name: 'Runner' } },
  });
  const output = Array.isArray(bundle) ? bundle[0] : bundle;
  if (!output || !('output' in output)) throw new Error('Runner build failed');
  const browser = await chromium.launch();
  try {
    const page = await browser.newPage({ offline: true });
    await page.addScriptTag({ content: output.output[0].code });
    return await page.evaluate(({ timers, scripts }) => {
      const runner = (window as unknown as { Runner: typeof import('./interval-runner') }).Runner;
      return Object.fromEntries(Object.entries(scripts).map(([name, steps]) => [
        name, runner.run(timers[name === 'OnTime' ? 'Mixed' : name]!, steps),
      ])) as Record<string, RunResult>;
    }, { timers, scripts });
  } finally {
    await browser.close();
  }
}

function observations({ exercises, days, program, setPlans, setLogs }: ProgramExport) {
  expect(days).toHaveLength(1);
  expect(days[0]!.programId).toBe(program.id);
  expect(exercises).toHaveLength(7);
  expect(setPlans).toHaveLength(16);
  expect(setLogs).toHaveLength(8);
  return exercises.sort((a, b) => a.order - b.order).map(ex => {
    expect(isValidRecord('exercises', ex)).toBe(true);
    expect(ex.programId).toBe(program.id);
    expect(ex.dayId).toBe(days[0]!.id);
    const { name, metric, timer, defaultSets, order, repRange, progression, restSeconds, lastSet, startWeight, perSide } = ex;
    const slots = setPlans.filter(p => p.exerciseId === ex.id).sort((a, b) => a.week - b.week || a.setNumber - b.setNumber);
    expect(slots).toHaveLength(2 * defaultSets);
    const results = slots.map(p => {
      expect(isValidRecord('setPlans', p)).toBe(true);
      expect(p.programId).toBe(program.id);
      const { week, setNumber, goalTime, goalWeight, goalReps, override } = p;
      const logs = setLogs.filter(l => l.setPlanId === p.id);
      expect(logs).toHaveLength(week === 1 ? 1 : 0);
      const log = logs[0];
      if (log) {
        expect(isValidRecord('setLogs', log)).toBe(true);
        expect(log.exerciseId).toBe(ex.id);
        expect(log.programId).toBe(program.id);
        expect(log.week).toBe(week);
      }
      return { week, setNumber, goalTime, goalWeight, goalReps, override, actual: log && {
        done: log.done, type: log.type, rounds: log.actualRounds, reps: log.actualReps,
        time: log.actualTime, weight: log.actualWeight,
      } };
    });
    return { name, metric, timer, defaultSets, order, repRange, progression, restSeconds, lastSet, startWeight, perSide, results };
  });
}

it('matches interval phases, boundary readings, native creation and import, and both returns to web', async () => {
  const directory = process.env.INTERVAL_REPLAY_DIR!;
  const read = (name: string) => JSON.parse(readFileSync(join(directory, name + '.json'), 'utf8'));
  const seedOnly = process.env.INTERVAL_STAGE === 'seed';
  const runs: Record<string, RunResult> = seedOnly ? {} : await webRuns(read('actions'));
  if (!seedOnly) {
    writeFileSync(join(directory, 'web-results.json'), JSON.stringify(runs));
    expect(Object.keys(runs).sort()).toEqual(['Bike', 'Circuit', 'Minute', 'Mixed', 'OnTime']);
    for (const source of ['native', 'imported']) expect(read(source + '-results')).toStrictEqual(runs);
  }
  await db.delete();
  await db.open();
  vi.useFakeTimers({ toFake: ['Date'], now: 1_800_000_000_000 });
  try {
    const program = await createProgram({ name: 'Intervals', weeks: 2, isTemplate: false });
    const day = await addDay(program, 'Mixed', 'strength');
    const base = { ...blankExercise('kg'), defaultSets: 1 };
    for (const [name, timer] of Object.entries(timers)) {
      await addExercise(day, { ...base, name, metric: 'interval', timer,
        repRange: describeTimer(timer).slice(0, 40), defaultSets: name === 'Mixed' ? 2 : 1 });
    }
    await addExercise(day, { ...base, name: 'Row', startWeight: 20 });
    await addExercise(day, { ...base, name: 'Chin-up', metric: 'reps_only', repRange: defaultRange('reps_only') });
    await addExercise(day, { ...base, name: 'Hold', metric: 'time', repRange: defaultRange('time') });
    const seed = await exportProgram(program);
    if (seedOnly) {
      writeFileSync(join(directory, 'web.json'), JSON.stringify(seed));
      return;
    }
    const clocks = read('clocks');
    for (const [name, timer] of Object.entries(timers)) {
      const phases = timeline(timer, 3);
      const samples = Array.from({ length: timerSeconds(timer) + 5 }, (_, i) => {
        const p = positionAt(phases, i);
        return [p.index, p.left, p.remaining, Number(p.done)];
      });
      expect(clocks[name]).toEqual({ phases, samples, kind: resultKind(timer), rounds: emomRounds(timer) });
    }
    const results: Record<string, Partial<ReturnType<typeof goalValues>>> = {
      Bike: { reps: 12 }, Minute: { rounds: runs.Minute!.emomRounds },
      Circuit: { rounds: runs.Circuit!.rounds, reps: 2 }, Mixed: { time: runs.Mixed!.seconds },
      Row: { weight: 20, reps: 12 }, 'Chin-up': { reps: 8 }, Hold: { time: 45 },
    };
    for (const ex of [...seed.exercises].sort((a, b) => a.order - b.order)) {
      for (let n = 1; n <= ex.defaultSets; n++) {
        const plan = seed.setPlans.find(p => p.exerciseId === ex.id && p.week === 1 && p.setNumber === n)!;
        if (n === 2) await logSet(plan.id, {}, false);
        else await logSet(plan.id, actualsFor(ex, { ...goalValues(ex, plan, undefined), ...results[ex.name] }));
        vi.advanceTimersByTime(1000);
      }
    }
    const reference = observations(await exportProgram(program));
    for (const name of ['native', 'imported']) {
      const file = parseExport(read(name));
      expect(observations(file)).toStrictEqual(reference);
      expect(observations(await exportProgram(await importProgram(file)))).toStrictEqual(reference);
    }
  } finally {
    vi.useRealTimers();
    db.close();
  }
}, 30000);
