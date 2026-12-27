/*
 * Canonical JSON for the parity fixtures (fixtures/parity/README.md): object keys sorted by code
 * unit, arrays in their own order, `undefined` dropped from objects (a missing field and an
 * undefined one are the same record), integers written exactly, two-space indent and one newline
 * at the end. Maps become arrays of [key, value] pairs and Sets arrays, both in insertion order,
 * so nothing about their order is lost. A number that JSON can't hold (NaN, ±Infinity) or an
 * integer past 2^53 is an error, never a silent change.
 */

type Json = null | boolean | number | string | Json[] | { [k: string]: Json };

export function toJsonValue(v: unknown, path = '$'): Json | undefined {
  if (v === undefined || typeof v === 'function') return undefined;
  if (v === null) return null;
  if (typeof v === 'boolean' || typeof v === 'string') return v;
  if (typeof v === 'number') {
    if (!Number.isFinite(v)) throw new Error(`canonical JSON: ${path} is ${v}`);
    if (Number.isInteger(v) && !Number.isSafeInteger(v)) throw new Error(`canonical JSON: ${path} is past 2^53 (${v})`);
    return Object.is(v, -0) ? 0 : v;
  }
  if (typeof v === 'bigint') throw new Error(`canonical JSON: ${path} is a bigint`);
  if (v instanceof Map) return [...v.entries()].map(([k, x], i) => [toJsonValue(k, `${path}<key ${i}>`) ?? null, toJsonValue(x, `${path}<${String(k)}>`) ?? null]);
  if (v instanceof Set) return [...v].map((x, i) => toJsonValue(x, `${path}[${i}]`) ?? null);
  if (Array.isArray(v)) return v.map((x, i) => toJsonValue(x, `${path}[${i}]`) ?? null);
  if (v instanceof Date) return v.toISOString();
  if (typeof v === 'object') {
    const out: { [k: string]: Json } = {};
    for (const k of Object.keys(v).sort(compareKeys)) {
      const x = toJsonValue((v as Record<string, unknown>)[k], `${path}.${k}`);
      if (x !== undefined) out[k] = x;
    }
    return out;
  }
  throw new Error(`canonical JSON: ${path} has type ${typeof v}`);
}

/** Code-unit order, the same as Swift's `String` comparison on these ASCII keys and `JSONEncoder.OutputFormatting.sortedKeys`. */
export const compareKeys = (a: string, b: string): number => (a < b ? -1 : a > b ? 1 : 0);

/**
 * The canonical text of `v`, ending in one newline. Written by hand rather than with
 * JSON.stringify on a sorted object: a JS object lists integer-like keys ("2", "10", as in an
 * exercise's weekSetCounts) first and numerically, whatever order they were added in.
 */
export function canonicalJson(v: unknown): string {
  return `${write(toJsonValue(v) ?? null, '')}\n`;
}

function write(v: Json, indent: string): string {
  if (v === null || typeof v !== 'object') return JSON.stringify(v);
  const inner = `${indent}  `;
  if (Array.isArray(v)) return v.length === 0 ? '[]' : `[\n${v.map((x) => inner + write(x, inner)).join(',\n')}\n${indent}]`;
  const keys = Object.keys(v).sort(compareKeys);
  return keys.length === 0 ? '{}' : `{\n${keys.map((k) => `${inner}${JSON.stringify(k)}: ${write(v[k]!, inner)}`).join(',\n')}\n${indent}}`;
}
