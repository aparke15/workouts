import { expect, it } from 'vitest';
import { BUILT_IN, type SharedEntry } from './library';
import { canReport, reportUrl } from './report';

const shared = (more: Partial<SharedEntry> = {}): SharedEntry => ({
  id: '00000000-0000-4000-8000-0000000000aa', name: 'Synthetic twist & press +5', metric: 'weight_reps', muscles: [], equipment: [], status: 'approved', mine: false, ...more,
});

it('only offers a report on approved exercises someone else suggested', () => {
  expect(canReport(shared())).toBe(true);
  expect(canReport(shared({ mine: true }))).toBe(false);
  expect(canReport(shared({ status: 'pending', mine: true }))).toBe(false);
  expect(canReport(BUILT_IN[0])).toBe(false);
  expect(canReport(undefined)).toBe(false);
});

it('names the exercise and its id in the email, and nothing else', () => {
  const body = (url: string) => decodeURIComponent(url.split('&body=')[1]!);
  const url = reportUrl(shared());
  expect(url).toMatch(/^mailto:support@integratedsoftware\.dev\?subject=workout%20guy%3A%20report%20a%20problem&body=/);
  expect(url).toContain('%26%20press%20%2B5');
  expect(body(url)).toBe('exercise: Synthetic twist & press +5\nlibrary id: 00000000-0000-4000-8000-0000000000aa\n\nwhat happened:\n\n');
  // An id that isn't one of ours is left out.
  expect(body(reportUrl(shared({ id: 'x&cc=a@example.invalid\ud800' })))).toBe('exercise: Synthetic twist & press +5\n\nwhat happened:\n\n');
  expect(body(reportUrl())).toBe('what happened:\n\n');
});
