import { createHash } from 'node:crypto';
import { describe, expect, it } from 'vitest';
import { makeNonce } from './GoogleButton';

describe('makeNonce', () => {
  it("gives a fresh random nonce and the SHA-256 hex Supabase compares against Google's token", async () => {
    const a = await makeNonce();
    const b = await makeNonce();
    expect(a.raw).toMatch(/^[0-9a-f]{64}$/);
    expect(a.raw).not.toBe(b.raw);
    expect(a.hashed).toBe(createHash('sha256').update(a.raw).digest('hex'));
  });
});
