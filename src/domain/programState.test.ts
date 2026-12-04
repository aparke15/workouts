import { describe, expect, it } from 'vitest';
import { displacedText, entriesOf, lineup, resolved, transition, type ProgramAction } from './programState';
import type { Program, ProgramState, ProgramType } from './types';

/*
 * A space is written as one line per program: "name:type status[@time][>after]", e.g.
 * "a active@2", "r:cardio next@3>q". Type defaults to strength; time is the state's updatedAt.
 * "name" alone is a program with no state (inactive).
 */
function space(...lines: string[]) {
  const programs: Program[] = [];
  const states: ProgramState[] = [];
  for (const line of lines) {
    const m = /^(\w+)(?::(\w+))?(?: (\w+)(?:@(\d+))?(?:>(\w+))?)?$/.exec(line);
    if (!m) throw new Error(`bad line: ${line}`);
    const [, id, type, status, at, after] = m;
    programs.push({ id: id!, name: id!, notes: '', isTemplate: false, weeks: 6, createdAt: 0, updatedAt: 0, ...(type && { type: type as ProgramType }) });
    if (status) states.push({ id: id!, programId: id!, status: status as ProgramState['status'], after, createdAt: 0, updatedAt: Number(at ?? 1) });
  }
  return entriesOf(programs, states);
}

/** The writes, one string each: "a inactive", "b next>a", "c ended". */
const writesOf = (lines: string[], action: ProgramAction) =>
  transition(space(...lines), action).writes.map((w) => [w.programId, w.state.status + (w.state.after ? `>${w.state.after}` : '')].join(' '));

const displacedOf = (lines: string[], action: ProgramAction) =>
  transition(space(...lines), action).displaced.map((d) => `${d.program.id} was ${d.was}${d.after ? `>${d.after.id}` : ''}`);

describe('reading: current and next', () => {
  const cases: { name: string; space: string[]; want: string[] }[] = [
    { name: 'one current program, nothing queued', space: ['a active', 'b'], want: ['strength a'] },
    { name: 'one current per type, in type order', space: ['m:mobility active', 'r:cardio active', 'a active'], want: ['strength a', 'cardio r', 'mobility m'] },
    { name: 'the one queued after the current one', space: ['a active', 'b next>a'], want: ['strength a, then b'] },
    { name: 'queued after a program that is not current: not next', space: ['a active', 'x', 'b next>x'], want: ['strength a'] },
    { name: 'two made current: the one made current most recently wins', space: ['a active@1', 'b active@5', 'c active@3'], want: ['strength b'] },
    { name: 'made current at the same moment: the larger id wins, on every phone', space: ['b active@2', 'a active@2'], want: ['strength b'] },
    { name: 'two queued: the one queued most recently wins', space: ['a active', 'b next@4>a', 'c next@9>a', 'd next@2>a'], want: ['strength a, then c'] },
    { name: 'queued after the loser of two currents: not next', space: ['a active@1', 'b active@2', 'c next>a'], want: ['strength b'] },
    { name: 'ended and inactive programs are never current', space: ['a ended', 'b inactive'], want: [] },
  ];
  it.each(cases)('$name', ({ space: s, want }) => {
    expect(lineup(space(...s)).map((l) => `${l.type} ${l.current.program.id}${l.next ? `, then ${l.next.program.id}` : ''}`)).toEqual(want);
  });

  it('the losers read as inactive', () => {
    const read = resolved(space('a active@1', 'b active@2', 'c next@1>b', 'd next@3>b', 'e next>a', 'f ended'));
    expect(Object.fromEntries(read.map((e) => [e.program.id, e.status + (e.after ? `>${e.after}` : '')]))).toEqual({
      a: 'inactive',
      b: 'active',
      c: 'inactive',
      d: 'next>b',
      e: 'inactive',
      f: 'ended',
    });
  });

  it('leaves out drafts, templates and deleted programs; a program from before states is ended if it has endedAt', () => {
    const p = (id: string, extra: Partial<Program>) => ({ id, name: id, notes: '', isTemplate: false, weeks: 6, createdAt: 0, updatedAt: 0, ...extra });
    const entries = entriesOf([p('d', { draft: true }), p('t', { isTemplate: true }), p('x', { deletedAt: 1 }), p('old', { endedAt: 7 }), p('new', {})], []);
    expect(entries.map((e) => `${e.program.id} ${e.status}`)).toEqual(['old ended', 'new inactive']);
  });
});

describe('transitions', () => {
  const cases: { name: string; space: string[]; action: ProgramAction; writes: string[]; displaced?: string[] }[] = [
    // make current
    { name: 'make current with nothing current', space: ['a'], action: { kind: 'makeCurrent', id: 'a' }, writes: ['a active'] },
    {
      name: 'make current replaces the current one, which goes inactive',
      space: ['a active', 'b'],
      action: { kind: 'makeCurrent', id: 'b' },
      writes: ['a inactive', 'b active'],
      displaced: ['a was current'],
    },
    {
      name: 'make current also sends what was queued after the old one to inactive',
      space: ['a active', 'q next>a', 'b'],
      action: { kind: 'makeCurrent', id: 'b' },
      writes: ['a inactive', 'q inactive', 'b active'],
      displaced: ['a was current', 'q was next>a'],
    },
    {
      name: 'start a queued program now: only the current one steps aside',
      space: ['a active', 'q next>a'],
      action: { kind: 'makeCurrent', id: 'q' },
      writes: ['a inactive', 'q active'],
      displaced: ['a was current'],
    },
    { name: 'other types are untouched', space: ['a active', 'r:cardio active', 'b:cardio'], action: { kind: 'makeCurrent', id: 'b' }, writes: ['r inactive', 'b active'], displaced: ['r was current'] },
    { name: 'making the current one current again changes nothing else', space: ['a active', 'q next>a'], action: { kind: 'makeCurrent', id: 'a' }, writes: ['a active'] },
    // change type
    {
      name: 'a current program changing type takes over the new type',
      space: ['a active', 'r:cardio active', 'q:cardio next>r'],
      action: { kind: 'changeType', id: 'a', type: 'cardio' },
      writes: ['r inactive', 'q inactive', 'a active'],
      displaced: ['r was current', 'q was next>r'],
    },
    { name: 'a program that is not current just changes type', space: ['a active', 'b', 'r:cardio active'], action: { kind: 'changeType', id: 'b', type: 'cardio' }, writes: [] },
    // queue
    { name: 'queue after the current one', space: ['a active', 'b'], action: { kind: 'queue', id: 'b' }, writes: ['b next>a'] },
    {
      name: 'queue replaces what was queued, which goes inactive',
      space: ['a active', 'b next>a', 'c'],
      action: { kind: 'queue', id: 'c' },
      writes: ['b inactive', 'c next>a'],
      displaced: ['b was next>a'],
    },
    { name: 'queue follows the current one of its own type', space: ['a active', 'r:cardio active', 'b:cardio'], action: { kind: 'queue', id: 'b' }, writes: ['b next>r'] },
    // take out of queue
    { name: 'take out of the queue', space: ['a active', 'b next>a'], action: { kind: 'unqueue', id: 'b' }, writes: ['b inactive'] },
    // end
    { name: 'end the current one with nothing queued', space: ['a active'], action: { kind: 'end', id: 'a', at: 9 }, writes: ['a ended'] },
    { name: 'end the current one: the queued one becomes current', space: ['a active', 'b next>a'], action: { kind: 'end', id: 'a', at: 9 }, writes: ['a ended', 'b active'] },
    { name: 'end a program that is not current: nothing starts', space: ['a active', 'x', 'b next>x'], action: { kind: 'end', id: 'x', at: 9 }, writes: ['b inactive', 'x ended'] },
    // reopen
    { name: 'reopen with nothing current of its type: current', space: ['a ended', 'r:cardio active'], action: { kind: 'reopen', id: 'a' }, writes: ['a active'] },
    { name: 'reopen with something current of its type: inactive', space: ['a ended', 'b active'], action: { kind: 'reopen', id: 'a' }, writes: ['a inactive'] },
    // the two conflict rules, carried into writes
    {
      name: 'two current: the older one is written inactive, so ending the winner does not bring it back',
      space: ['a active@1', 'b active@2'],
      action: { kind: 'end', id: 'b', at: 9 },
      writes: ['a inactive', 'b ended'],
    },
    {
      name: 'two queued: the older one is written inactive, so taking the winner out does not bring it back',
      space: ['a active', 'b next@1>a', 'c next@2>a'],
      action: { kind: 'unqueue', id: 'c' },
      writes: ['b inactive', 'c inactive'],
    },
    {
      name: 'two current: making the older one current displaces the newer',
      space: ['a active@1', 'b active@2'],
      action: { kind: 'makeCurrent', id: 'a' },
      writes: ['a active', 'b inactive'],
      displaced: ['b was current'],
    },
    {
      name: 'two queued: ending the current one starts the newer',
      space: ['a active', 'b next@1>a', 'c next@2>a'],
      action: { kind: 'end', id: 'a', at: 9 },
      writes: ['b inactive', 'a ended', 'c active'],
    },
  ];
  it.each(cases)('$name', ({ space: s, action, writes, displaced = [] }) => {
    expect(writesOf(s, action)).toEqual(writes);
    expect(displacedOf(s, action)).toEqual(displaced);
  });

  it('end stamps the end time and names the program it started', () => {
    const t = transition(space('a active', 'b next>a'), { kind: 'end', id: 'a', at: 42 });
    expect(t.writes[0]).toEqual({ programId: 'a', state: { status: 'ended', endedAt: 42 } });
    expect(t.started?.id).toBe('b');
    expect(transition(space('a active'), { kind: 'end', id: 'a', at: 42 }).started).toBeUndefined();
  });

  it.each([
    { space: ['b'], action: { kind: 'queue', id: 'b' } as const, error: 'there is no active program to follow' },
    { space: ['a active'], action: { kind: 'queue', id: 'a' } as const, error: "that's the active program" },
    { space: ['a'], action: { kind: 'makeCurrent', id: 'zz' } as const, error: 'program not found' },
  ])('refuses: $error', ({ space: s, action, error }) => {
    expect(() => transition(space(...s), action)).toThrow(error);
  });
});

describe('displacedText', () => {
  it('says what moves where, for you or for a client', () => {
    const { displaced } = transition(space('a active', 'q next>a', 'b'), { kind: 'makeCurrent', id: 'b' });
    expect(displacedText(displaced)).toEqual(['a, the current strength program, moves to inactive with its logs.', 'q, queued after a, moves to inactive.']);
    expect(displacedText(displaced, 'Sam')[0]).toBe("a, Sam's current strength program, moves to inactive with its logs.");
  });
});
