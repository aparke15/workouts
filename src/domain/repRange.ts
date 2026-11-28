export interface RepRange {
  min: number;
  max: number;
  /** 'reps' for counts, 'seconds' for timed ranges like "30s-45s". */
  kind: 'reps' | 'seconds';
}

const PART = /^(\d+(?:\.\d+)?)\s*(s|sec|m|min)?$/i;

function parsePart(raw: string): { value: number; unit?: 's' | 'm' } | null {
  const m = PART.exec(raw.trim());
  if (!m || m[1] === undefined) return null;
  const unit = m[2]?.toLowerCase();
  return { value: Number(m[1]), unit: unit === undefined ? undefined : unit.startsWith('m') ? 'm' : 's' };
}

/**
 * Parses "8-12", "10", "30s-45s", "30-45s", "1m-2m", "20m".
 * Returns null when the text isn't a range.
 */
export function parseRepRange(text: string): RepRange | null {
  const parts = text.split(/\s*[-–]\s*/);
  if (parts.length < 1 || parts.length > 2) return null;
  const parsed = parts.map(parsePart);
  if (parsed.some((p) => p === null)) return null;
  const [a, b] = parsed as [{ value: number; unit?: 's' | 'm' }, { value: number; unit?: 's' | 'm' } | undefined];
  const unit = b?.unit ?? a.unit;
  const aUnit = a.unit ?? unit;
  const toVal = (v: number, u: 's' | 'm' | undefined) => (u === 'm' ? v * 60 : v);
  const min = toVal(a.value, aUnit);
  const max = b ? toVal(b.value, b.unit ?? unit) : min;
  if (min <= 0 || max < min) return null;
  return { min, max, kind: unit ? 'seconds' : 'reps' };
}

export function formatSeconds(total: number): string {
  const s = Math.round(total);
  if (s < 60) return `${s}s`;
  const m = Math.floor(s / 60);
  const r = s % 60;
  return r === 0 ? `${m}m` : `${m}:${String(r).padStart(2, '0')}`;
}
