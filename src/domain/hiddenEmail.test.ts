import { expect, it } from 'vitest';
import { spaceLabel } from '../sync/status';
import { hiddenDetail, isHiddenEmail, trainerName } from './hiddenEmail';

it("never shows an address hidden by Apple as a trainer's name", () => {
  const hidden = 'Abc123@PrivateRelay.appleid.com';
  expect(isHiddenEmail(hidden)).toBe(true);
  expect(isHiddenEmail('someone@privaterelay.appleid.com.example.test')).toBe(false);
  expect(isHiddenEmail(undefined)).toBe(false);
  expect([hidden, undefined, 'coach@example.test'].map(trainerName)).toEqual(['your trainer', 'your trainer', 'coach@example.test']);
  expect([hidden, undefined, 'coach@example.test'].map(hiddenDetail)).toEqual(['hidden email Abc123', undefined, undefined]);
  const space = { id: 's', name: 'x', role: 'client' as const, personal: false, members: 2 };
  expect(spaceLabel({ ...space, trainerEmail: hidden })).toBe('training with your trainer');
});
