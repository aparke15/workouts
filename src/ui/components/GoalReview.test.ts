import { createElement } from 'react';
import { renderToStaticMarkup } from 'react-dom/server';
import { expect, it } from 'vitest';
import { GoalConflict } from '../../db/restoredGoals';
import { GoalReview } from './GoalReview';

function render(blocked?: string, source: 'backup' | 'server' = 'backup', copies: string[] = [], open = false) {
  const local = { id: 'p', programId: 'a', exerciseId: 'b', week: 3, setNumber: 2, createdAt: 1, updatedAt: 2,
    goalWeight: 40, goalReps: 8, override: { weight: 60, propagate: true } };
  const incoming = { ...local, override: undefined, goalWeight: 0, goalTime: 30 };
  const group = { program: 'block', exercise: 'press', week: 3, unit: 'kg', incomingUnit: 'kg',
    localSide: {}, incomingSide: {}, sets: [{ local, incoming }] } as const;
  const review = new GoalConflict(['day 1 (Monday) · exercise 1', 'day 2 (Thursday) · exercise 2'].map((location, i) => ({
    ...(open ? { manualOnly: true as const } : {}),
    ...group, location, sets: [...group.sets], localSide: i ? { weight: true, amount: true } : {},
    incomingSide: i ? { weight: true, amount: true } : {},
  })), blocked, copies);
  return renderToStaticMarkup(createElement(GoalReview, { review, source, busy: false, onCancel() {}, onConfirm() {} }));
}

it('shows effective and generated values without preselecting a side', () => {
  const html = render();
  expect(html).toContain('the workout shows the newer one');
  expect(html).toContain('block · press · week 3');
  expect(html).toContain('day 1 (Monday) · exercise 1');
  expect(html).toContain('day 2 (Thursday) · exercise 2');
  expect(html).toContain('60 kg / side · 8 reps / side');
  expect(html).toContain('set 2 · 60 kg · 8 reps');
  expect(html).toContain('continues into later weeks · base 40 kg');
  expect(html).toContain('0 kg · 8 reps · 30 sec (generated)');
  expect(html).not.toMatch(/checked=/);
  expect(html).toMatch(/<button[^>]*disabled[^>]*>confirm choices and restore/);
  expect(html).toContain('cancel');
});

it('asks about the manual choice alone when the open week will be recalculated', () => {
  const html = render(undefined, 'server', [], true);
  expect(html).toContain('we can’t tell which goal was changed last');
  expect(html).toContain('manual 60 kg (continues into later weeks)');
  expect(html).toContain('use automatic progression');
  expect(html).not.toContain('a week you trained');
  expect(html).not.toContain('base 40 kg');
  expect(html).not.toMatch(/checked=/);
  expect(html).toMatch(/<button[^>]*disabled[^>]*>confirm choices and sync/);
});

it('offers no confirmation for an ambiguous history', () => {
  expect(render('cannot match')).toContain('cannot match');
  expect(render('cannot match')).not.toContain('confirm choices');
});

function ordinary(blocked: boolean) {
  const local = { id: 'p', programId: 'a', exerciseId: 'b', week: 4, setNumber: 1, createdAt: 1, updatedAt: 2,
    goalWeight: 45, goalReps: 5, override: { weight: 70, propagate: false } };
  const incoming = { ...local, override: { weight: 80, propagate: false } };
  const review = new GoalConflict([{
    program: 'strength', exercise: 'press', week: 4, location: 'Monday', manualOnly: true,
    unit: 'lb', incomingUnit: blocked ? 'kg' : 'lb', localSide: { weight: true }, incomingSide: blocked ? {} : { weight: true },
    sets: [{ local, incoming }],
  }], blocked ? 'units changed' : undefined, [], false, blocked ? 'owner' : 'client');
  return renderToStaticMarkup(createElement(GoalReview, { review, source: 'server', busy: false, onCancel() {}, onConfirm() {} }));
}

it('keeps original and current units separate in a blocked ordinary comparison', () => {
  const html = ordinary(true);
  expect(html).toContain('70 lb / side');
  expect(html).toContain('80 kg');
  expect(html).not.toMatch(/70 kg|80 kg \/ side|type="radio"|confirm choices|keep both copies|sign out/);
});

it('lets a client review both goals but only select the trainer goal', () => {
  const html = ordinary(false);
  expect(html).toContain('manual 70 lb / side');
  expect(html).toContain('manual 80 lb / side');
  expect(html).toContain('use trainer’s goal');
  expect(html.match(/type="radio"/g)).toHaveLength(1);
  expect(html).not.toMatch(/keep this device|checked=/);
  expect(html).toMatch(/<button[^>]*disabled[^>]*>confirm choices and sync/);
});

it('offers to keep both copies of a blocked first load, by name', () => {
  const html = render('cannot match', 'server', ['block (device copy 2026-12-25)']);
  expect(html).toMatch(/<button[^>]*>keep both copies and sync/);
  expect(html).toContain('saved as “block (device copy 2026-12-25)”');
  expect(html).not.toContain('confirm choices');
  expect(html).not.toContain('your choice changes goals only');
  // Both versions show, with nothing to pick.
  expect(html).toContain('60 kg');
  expect(html).not.toContain('type="radio"');
});

it('mentions no copy where there is none to make', () => {
  const client = render('only the program owner can change these goals.', 'server');
  expect(client).toContain('export it');
  const file = render('cannot match');
  expect(file).toContain('nothing from the file was restored');
  for (const html of [client, file, render(undefined, 'server')]) expect(html).not.toMatch(/keep both|device copy/);
});
