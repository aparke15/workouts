import { describe, expect, it } from 'vitest';
import {
  describeTimer,
  emomRounds,
  isValidTimer,
  newBlock,
  parseDuration,
  phaseStart,
  positionAt,
  resultKind,
  single,
  timeline,
  timerSeconds,
  type IntervalTimer,
} from './intervals';

const kinds = (t: IntervalTimer, countdown = 0) => timeline(t, countdown).map((p) => `${p.kind}${p.seconds}`);

describe('timeline', () => {
  it('runs a tabata as work and rest, leaving off the rest at the very end', () => {
    const t = single({ kind: 'tabata', work: 20, rest: 10, rounds: 3 });
    expect(kinds(t)).toEqual(['work20', 'rest10', 'work20', 'rest10', 'work20']);
    expect(timerSeconds(single(newBlock('tabata')))).toBe(8 * 30 - 10);
  });

  it('puts the countdown first', () => {
    expect(kinds(single({ kind: 'amrap', time: 600 }), 5)).toEqual(['ready5', 'amrap600']);
    expect(kinds(single({ kind: 'amrap', time: 600 }), 0)).toEqual(['amrap600']);
  });

  it('has an EMOM round per interval, numbered', () => {
    const p = timeline(single({ kind: 'emom', every: 60, rounds: 3, label: 'swings' }));
    expect(p.map((x) => [x.kind, x.round, x.rounds, x.label])).toEqual([
      ['emom', 1, 3, 'swings'],
      ['emom', 2, 3, 'swings'],
      ['emom', 3, 3, 'swings'],
    ]);
  });

  it('repeats a HIIT timer with rest between times through, not after the last', () => {
    const t: IntervalTimer = {
      blocks: [
        { kind: 'work', time: 40, label: 'burpees' },
        { kind: 'rest', time: 20 },
        { kind: 'amrap', time: 60 },
      ],
      repeat: 2,
      restBetween: 90,
    };
    expect(kinds(t)).toEqual(['work40', 'rest20', 'amrap60', 'rest90', 'work40', 'rest20', 'amrap60']);
    expect(timeline(t)[4]).toMatchObject({ label: 'burpees', repeat: 2, repeats: 2 });
  });

  it('drops a zero-second rest', () => {
    expect(kinds(single({ kind: 'tabata', work: 30, rest: 0, rounds: 2 }))).toEqual(['work30', 'work30']);
  });
});

describe('positionAt', () => {
  const phases = timeline(single({ kind: 'tabata', work: 20, rest: 10, rounds: 2 }), 5); // ready5 work20 rest10 work20
  it('finds the phase and time left in it', () => {
    expect(positionAt(phases, 0)).toMatchObject({ index: 0, left: 5, remaining: 55, done: false });
    expect(positionAt(phases, 5)).toMatchObject({ index: 1, into: 0, left: 20 });
    expect(positionAt(phases, 26.5)).toMatchObject({ index: 2, left: 8.5 });
  });
  it('is done at the end', () => {
    expect(positionAt(phases, 55)).toMatchObject({ index: 3, left: 0, remaining: 0, done: true });
    expect(positionAt(phases, 999).done).toBe(true);
  });
  it('knows where each phase starts', () => {
    expect([0, 1, 2, 3].map((i) => phaseStart(phases, i))).toEqual([0, 5, 25, 35]);
  });
});

describe('results', () => {
  it('logs by what the timer is', () => {
    expect(resultKind(single(newBlock('amrap')))).toBe('amrap');
    expect(resultKind(single(newBlock('emom')))).toBe('emom');
    expect(resultKind(single(newBlock('tabata')))).toBe('tabata');
    expect(resultKind(single(newBlock('work')))).toBe('time');
    // A rest around one block doesn't change it; two working blocks log time.
    expect(resultKind({ blocks: [newBlock('rest'), newBlock('amrap')], repeat: 1, restBetween: 0 })).toBe('amrap');
    expect(resultKind({ blocks: [newBlock('tabata'), newBlock('amrap')], repeat: 1, restBetween: 0 })).toBe('time');
  });
  it('counts EMOM rounds across times through', () => {
    expect(emomRounds({ blocks: [{ kind: 'emom', every: 60, rounds: 5 }], repeat: 3, restBetween: 60 })).toBe(15);
  });
});

describe('describeTimer', () => {
  it('reads like the gym calls it', () => {
    expect(describeTimer(single(newBlock('tabata')))).toBe('tabata 20/10 × 8');
    expect(describeTimer(single({ kind: 'emom', every: 60, rounds: 10, label: 'swings' }))).toBe('EMOM swings × 10');
    expect(describeTimer(single({ kind: 'emom', every: 90, rounds: 6 }))).toBe('every 1:30 × 6');
    expect(describeTimer(single({ kind: 'amrap', time: 720 }))).toBe('AMRAP 12 min');
    expect(describeTimer({ blocks: [newBlock('work'), newBlock('rest')], repeat: 4, restBetween: 0 })).toBe('2 blocks × 4 · 4 min');
  });
});

describe('isValidTimer', () => {
  it('accepts sane timers', () => {
    expect(isValidTimer(single(newBlock('tabata')))).toBe(true);
    expect(isValidTimer({ blocks: [newBlock('work'), { kind: 'rest', time: 15, label: 'breathe' }], repeat: 20, restBetween: 120 })).toBe(true);
  });
  it('refuses anything odd or too big', () => {
    const bad: unknown[] = [
      null,
      { blocks: [], repeat: 1, restBetween: 0 },
      { blocks: [{ kind: 'sprint', time: 30 }], repeat: 1, restBetween: 0 },
      { blocks: [{ kind: 'work', time: 0 }], repeat: 1, restBetween: 0 },
      { blocks: [{ kind: 'work', time: 1.5 }], repeat: 1, restBetween: 0 },
      { blocks: [{ kind: 'tabata', work: 20, rest: 10, rounds: 101 }], repeat: 1, restBetween: 0 },
      { blocks: [{ kind: 'work', time: 30, label: 'x'.repeat(61) }], repeat: 1, restBetween: 0 },
      { blocks: [newBlock('work')], repeat: 21, restBetween: 0 },
      { blocks: Array.from({ length: 31 }, () => newBlock('work')), repeat: 1, restBetween: 0 },
      // Over four hours in all.
      { blocks: [{ kind: 'amrap', time: 3600 }], repeat: 5, restBetween: 0 },
    ];
    for (const t of bad) expect(isValidTimer(t)).toBe(false);
  });
});

describe('parseDuration', () => {
  it('reads seconds, m:ss and minutes', () => {
    expect(['45', '45s', '1:30', '10m', '10 min', '1.5m', ' 2:05 '].map(parseDuration)).toEqual([45, 45, 90, 600, 600, 90, 125]);
    expect(['', 'abc', '1:75', '-5', '1:2'].map(parseDuration)).toEqual([undefined, undefined, undefined, undefined, undefined]);
  });
});
