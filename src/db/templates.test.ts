import 'fake-indexeddb/auto';
import { beforeEach, describe, expect, it } from 'vitest';
import { isValidRecord } from '../domain/validate';
import { db } from './db';
import { loadProgram } from './repo';
import { BUILTIN_TEMPLATES, createFromTemplate } from './templates';

beforeEach(async () => {
  await db.delete();
  await db.open();
});

describe('built-in templates', () => {
  for (const tpl of BUILTIN_TEMPLATES) {
    it(`"${tpl.name}" fills every day and builds a valid program with goals for every week`, async () => {
      expect(tpl.days.every((d) => (d.exercises?.length ?? 0) > 0)).toBe(true);
      // Start weights are personal; templates leave them blank.
      expect(tpl.days.flatMap((d) => d.exercises ?? []).every((e) => e.startWeight === undefined)).toBe(true);

      const full = (await loadProgram(await createFromTemplate(tpl, tpl.name)))!;
      expect(full.program.weeks).toBe(tpl.weeks);
      expect([...full.days].sort((a, b) => a.order - b.order).map((d) => d.name)).toEqual(tpl.days.map((d) => d.name));
      for (const d of full.days) {
        const exercises = full.exercises.filter((e) => e.dayId === d.id);
        expect(exercises.length).toBeGreaterThan(0);
        for (const e of exercises) {
          for (let w = 1; w <= tpl.weeks; w++) expect(full.plans.filter((p) => p.exerciseId === e.id && p.week === w)).toHaveLength(e.defaultSets);
        }
      }
      // Everything it creates passes the same checks as data synced from another phone.
      for (const [kind, rows] of [['programs', [full.program]], ['days', full.days], ['exercises', full.exercises], ['setPlans', full.plans]] as const) {
        for (const r of rows) expect(isValidRecord(kind, r)).toBe(true);
      }
    });
  }
});
