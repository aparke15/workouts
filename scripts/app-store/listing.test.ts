import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { expect, it } from 'vitest';

const ROOT = resolve(import.meta.dirname, '../..');
const listing = readFileSync(resolve(ROOT, 'docs/app-store/listing.md'), 'utf8');
const resource = (name: string) => JSON.parse(readFileSync(resolve(ROOT, `ios/WorkoutKit/Sources/WorkoutDomain/Resources/${name}.json`), 'utf8')) as Record<string, unknown[]>;

/** The count written under a heading, and the text in the block after it. */
function field(heading: string): { count: number; text: string } {
  const section = listing.split(`\n## ${heading}\n`)[1]!.split('\n## ')[0]!;
  return { count: Number(/^\n([\d]+) /.exec(section)![1]), text: /```text\n([\s\S]*?)\n```/.exec(section)![1]! };
}

it.each([
  ['Name', 30],
  ['Subtitle', 30],
  ['Promotional text', 170],
  ['Description', 4000],
  ['Copyright', 200],
])('%s has the length it says and fits', (heading, limit) => {
  const { count, text } = field(heading);
  expect(count).toBe(text.length);
  expect(text.length).toBeLessThanOrEqual(limit);
});

it('has keywords Apple accepts', () => {
  const { count, text } = field('Keywords');
  expect(count).toBe(Buffer.byteLength(text));
  expect(count).toBeLessThanOrEqual(100);
  const words = text.split(',');
  expect(new Set(words).size).toBe(words.length);
  for (const word of words) expect(word.length, word).toBeGreaterThan(2);
  const elsewhere = `${field('Name').text} ${field('Subtitle').text} Integrated Software Health Fitness`.toLowerCase().split(/\W+/);
  expect(words.filter((w) => elsewhere.includes(w))).toEqual([]);
});

it('counts the programs, workouts and exercises the app ships', () => {
  const { text } = field('Description');
  const templates = resource('builtin-templates');
  expect(text).toContain(`${templates['programs']!.length} ready-made programs or ${templates['workouts']!.length} single workouts`);
  expect(text).toContain(`${resource('exercise-library')['entries']!.length} exercises`);
});
