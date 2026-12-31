import { describe, expect, it } from 'vitest';
import { refusedReason } from './format';

describe('why the server refused a record', () => {
  it('says whose it is when the role is the reason, and how to tell size from the rest', () => {
    expect(refusedReason('too large')).toBe('too large to save to the server');
    expect(refusedReason('only the trainer can change programs')).toBe('only your trainer can change programs');
    expect(refusedReason('only your client writes their workout notes')).toBe('only your client can write their workout notes');
    expect(refusedReason('invalid')).toBe("the server can't read it");
  });
});
