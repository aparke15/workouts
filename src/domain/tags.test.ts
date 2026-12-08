import { describe, expect, it } from 'vitest';
import { allTags, cleanTag, cleanTags, hasTag } from './tags';
import type { Program } from './types';

const program = (id: string, tags?: string[], deletedAt?: number): Program => ({ id, name: id, weeks: 6, notes: '', isTemplate: false, createdAt: 1, updatedAt: 1, tags, deletedAt });

describe('tags', () => {
  it('cleans a tag: trimmed, lowercase, spaces collapsed, at most 30 long', () => {
    expect(cleanTag('  Hyper   Trophy ')).toBe('hyper trophy');
    expect(cleanTag('   ')).toBe('');
    expect(cleanTag('x'.repeat(40))).toHaveLength(30);
  });

  it('keeps a program to 10 tags without repeats or blanks', () => {
    expect(cleanTags(['A', 'a', ' ', 'b'])).toEqual(['a', 'b']);
    expect(cleanTags(Array.from({ length: 12 }, (_, i) => `t${i}`))).toHaveLength(10);
  });

  it('counts each tag once per live program, sorted by name', () => {
    const ps = [program('a', ['strength', 'beginner']), program('b', ['beginner', 'beginner']), program('c'), program('d', ['gone'], 5)];
    expect(allTags(ps)).toEqual([
      { tag: 'beginner', count: 2 },
      { tag: 'strength', count: 1 },
    ]);
  });

  it('filters by one tag, or shows everything without one', () => {
    expect(hasTag(program('a', ['x']), 'x')).toBe(true);
    expect(hasTag(program('a', ['x']), 'y')).toBe(false);
    expect(hasTag(program('a'), undefined)).toBe(true);
  });
});
