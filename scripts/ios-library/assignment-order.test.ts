import 'fake-indexeddb/auto';
import { readFileSync } from 'node:fs';
import { expect, it } from 'vitest';
import { summarizeClient } from '../../src/domain/clients';
import { entriesOf } from '../../src/domain/programState';
import type { BaseRecord, Program, ProgramState } from '../../src/domain/types';
import { assignToSpaces } from '../../src/sync/assign';

// The same synthetic records are bundled in WorkoutKitTests. State "b"
// belongs to program "a". The queue exercises UTF-16 versus scalar order.
const fixture = JSON.parse(readFileSync(new URL(
  '../../ios/WorkoutKit/Tests/WorkoutKitTests/AccountCases/assignment-order.json', import.meta.url,
), 'utf8')) as {
  at: number; programs: Program[]; states: ProgramState[]; copy: Program; active: string;
  activate: ProgramState[]; next: ProgramState[]; inactive: ProgramState[];
};

it.each(['activate', 'next', 'inactive'] as const)('preserves the state keys when assigning a program as %s', async mode => {
  const { at, programs, copy } = fixture;
  for (const states of [fixture.states, [...fixture.states].reverse()]) {
    const overview = summarizeClient({ programs, states, days: [], exercises: [], workouts: [], logs: [] }, at);
    expect(overview.active).toEqual([{ name: fixture.active, type: 'strength' }]);
    const writes: BaseRecord[] = [];
    const result = await assignToSpaces(
      { program: programs[0]!, days: [], exercises: [], plans: [] }, ['sam'],
      { name: copy.name, mode, keepWeights: false, now: () => at, newId: () => copy.id, unconfirmed: new Map() },
      {
        programsOf: async () => entriesOf(programs, states),
        remote: () => ({
          pull: async () => [],
          async push(rows) {
            for (const row of rows) if (row.kind === 'programStates') writes.push(row.data);
            return [];
          },
        }),
      },
    );
    expect(result.ok).toEqual(['sam']);
    expect(writes).toEqual(fixture[mode]);
  }
});
