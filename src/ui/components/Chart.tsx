import { useLayoutEffect, useRef, useState, type PointerEvent as RPointerEvent, type ReactNode, type RefObject } from 'react';

/*
 * Small hand-drawn SVG charts: no chart library, so the app stays light and the CSP needs nothing.
 * One series each, in the accent color. Lines are 2px with a faint area wash and an end dot;
 * columns are at most 24px wide with a rounded top; grid lines are recessive hairlines.
 * Drag (or hover) across a chart to read any point: horizontal drags scrub, vertical ones scroll.
 */

const ACCENT = 'var(--color-hit)';
const GRID = 'var(--color-raised)';
const SURFACE = 'var(--color-panel)';
const MUTED = 'var(--color-dim)';

function useWidth<T extends HTMLElement>(): [RefObject<T | null>, number] {
  const ref = useRef<T>(null);
  const [w, setW] = useState(0);
  useLayoutEffect(() => {
    const el = ref.current;
    if (!el) return;
    setW(el.clientWidth);
    const ro = new ResizeObserver(() => setW(el.clientWidth));
    ro.observe(el);
    return () => ro.disconnect();
  }, []);
  return [ref, w];
}

/** Up to ~4 round tick values covering [min, max]. */
export function niceTicks(min: number, max: number, count = 3): number[] {
  if (min === max) {
    const pad = Math.abs(min) * 0.1 || 1;
    min -= pad;
    max += pad;
  }
  const raw = (max - min) / count;
  const mag = 10 ** Math.floor(Math.log10(raw));
  const step = ([1, 2, 2.5, 5, 10].find((m) => m * mag >= raw) ?? 10) * mag;
  const out: number[] = [];
  for (let v = Math.floor(min / step) * step; v <= max + step * 0.001; v += step) out.push(Math.round(v * 1000) / 1000);
  if (out[out.length - 1]! < max) out.push(out[out.length - 1]! + step);
  return out;
}

const compact = (n: number) => (Math.abs(n) >= 10_000 ? `${Math.round(n / 1000)}K` : n.toLocaleString());

export interface Point {
  x: number;
  y: number;
  /** What the readout says at this point. */
  label: ReactNode;
}

function Readout({ children }: { children: ReactNode }) {
  return <div className="flex min-h-6 items-baseline gap-2 text-sm tabular-nums text-dim">{children}</div>;
}

/** Nearest point index to a pointer, by x. */
function useScrub(xs: number[], left: number) {
  const [i, setI] = useState<number | null>(null);
  const pick = (e: RPointerEvent<SVGSVGElement>) => {
    if (xs.length === 0) return;
    const x = e.clientX - e.currentTarget.getBoundingClientRect().left - left;
    let best = 0;
    for (let k = 1; k < xs.length; k++) if (Math.abs(xs[k]! - x) < Math.abs(xs[best]! - x)) best = k;
    setI(best);
  };
  const handlers = {
    onPointerDown: pick,
    onPointerMove: pick,
    onPointerLeave: () => setI(null),
    onPointerCancel: () => setI(null),
  };
  return [i, handlers] as const;
}

/** A line over time. `fallback` is the readout when nothing is picked (usually the latest value). */
export function LineChart({
  points,
  height = 180,
  format,
  fallback,
  label,
}: {
  points: Point[];
  height?: number;
  format: (y: number) => string;
  fallback?: ReactNode;
  label: string;
}) {
  const [ref, width] = useWidth<HTMLDivElement>();
  const pad = { top: 12, right: 12, bottom: 22, left: 40 };
  const innerW = Math.max(0, width - pad.left - pad.right);
  const innerH = height - pad.top - pad.bottom;
  const ys = points.map((p) => p.y);
  const ticks = niceTicks(Math.min(...ys), Math.max(...ys));
  const [y0, y1] = [ticks[0]!, ticks[ticks.length - 1]!];
  const [x0, x1] = [points[0]?.x ?? 0, points[points.length - 1]?.x ?? 1];
  const sx = (x: number) => (x1 === x0 ? innerW / 2 : ((x - x0) / (x1 - x0)) * innerW);
  const sy = (y: number) => innerH - ((y - y0) / (y1 - y0 || 1)) * innerH;
  const xs = points.map((p) => sx(p.x));
  const [picked, handlers] = useScrub(xs, pad.left);
  const path = points.map((p, k) => `${k ? 'L' : 'M'}${sx(p.x).toFixed(1)},${sy(p.y).toFixed(1)}`).join('');
  const last = points[points.length - 1];
  const shown = picked === null ? undefined : points[picked];
  const date = (t: number) => new Date(t).toLocaleDateString([], { month: 'short', day: 'numeric' });

  return (
    <div ref={ref} className="flex flex-col gap-1">
      <Readout>{shown ? shown.label : fallback}</Readout>
      {width > 0 && points.length > 0 && (
        <svg width={width} height={height} role="img" aria-label={label} className="touch-pan-y select-none" {...handlers}>
          <g transform={`translate(${pad.left},${pad.top})`}>
            {ticks.map((t) => (
              <g key={t}>
                <line x1={0} x2={innerW} y1={sy(t)} y2={sy(t)} stroke={GRID} strokeWidth={1} />
                <text x={-8} y={sy(t)} dy="0.32em" textAnchor="end" fontSize={11} fill={MUTED} className="tabular-nums">
                  {compact(t)}
                </text>
              </g>
            ))}
            <text x={0} y={innerH + 16} fontSize={11} fill={MUTED}>
              {date(x0)}
            </text>
            {x1 !== x0 && (
              <text x={innerW} y={innerH + 16} fontSize={11} fill={MUTED} textAnchor="end">
                {date(x1)}
              </text>
            )}
            {points.length > 1 && (
              <>
                <path d={`${path}L${sx(x1).toFixed(1)},${innerH}L${sx(x0).toFixed(1)},${innerH}Z`} fill={ACCENT} opacity={0.1} />
                <path d={path} fill="none" stroke={ACCENT} strokeWidth={2} strokeLinejoin="round" strokeLinecap="round" />
              </>
            )}
            {shown && <line x1={xs[picked!]} x2={xs[picked!]} y1={0} y2={innerH} stroke={MUTED} strokeWidth={1} />}
            {(shown ?? last) && <circle cx={sx((shown ?? last)!.x)} cy={sy((shown ?? last)!.y)} r={5} fill={ACCENT} stroke={SURFACE} strokeWidth={2} />}
            {!shown && last && points.length > 1 && (
              <text x={sx(last.x) - 8} y={sy(last.y) - 10} textAnchor="end" fontSize={12} fontWeight={600} fill="var(--color-ink)" className="tabular-nums">
                {format(last.y)}
              </text>
            )}
          </g>
        </svg>
      )}
    </div>
  );
}

export interface Bar {
  key: string | number;
  value: number;
  /** Under the column, when there's room. */
  tick: string;
  label: ReactNode;
  /** Drawn in the accent; the rest are muted (e.g. this week). */
  current?: boolean;
}

/** Columns from one baseline. The current one is in the accent and labeled at its cap. */
export function BarChart({ bars, height = 140, format, fallback, label }: { bars: Bar[]; height?: number; format: (v: number) => string; fallback?: ReactNode; label: string }) {
  const [ref, width] = useWidth<HTMLDivElement>();
  const pad = { top: 18, right: 4, bottom: 20, left: 4 };
  const innerW = Math.max(0, width - pad.left - pad.right);
  const innerH = height - pad.top - pad.bottom;
  const max = Math.max(1, ...bars.map((b) => b.value));
  const slot = bars.length ? innerW / bars.length : 0;
  const bw = Math.max(2, Math.min(24, slot - 2));
  const xs = bars.map((_, k) => k * slot + slot / 2);
  const [picked, handlers] = useScrub(xs, pad.left);
  const shown = picked === null ? undefined : bars[picked];
  const tickEvery = Math.ceil(bars.length / Math.max(1, Math.floor(innerW / 44)));

  return (
    <div ref={ref} className="flex flex-col gap-1">
      <Readout>{shown ? shown.label : fallback}</Readout>
      {width > 0 && (
        <svg width={width} height={height} role="img" aria-label={label} className="touch-pan-y select-none" {...handlers}>
          <g transform={`translate(${pad.left},${pad.top})`}>
            <line x1={0} x2={innerW} y1={innerH} y2={innerH} stroke={GRID} strokeWidth={1} />
            {bars.map((b, k) => {
              const h = (b.value / max) * innerH;
              const x = xs[k]! - bw / 2;
              const r = Math.min(4, bw / 2, h);
              const on = picked === k || (picked === null && b.current);
              return (
                <g key={b.key}>
                  {h > 0 && (
                    <path
                      d={`M${x},${innerH}V${innerH - h + r}Q${x},${innerH - h} ${x + r},${innerH - h}H${x + bw - r}Q${x + bw},${innerH - h} ${x + bw},${innerH - h + r}V${innerH}Z`}
                      fill={on ? ACCENT : 'var(--color-line)'}
                    />
                  )}
                  {b.current && picked === null && b.value > 0 && (
                    <text x={xs[k]} y={innerH - h - 6} textAnchor="middle" fontSize={12} fontWeight={600} fill="var(--color-ink)" className="tabular-nums">
                      {format(b.value)}
                    </text>
                  )}
                  {(bars.length - 1 - k) % tickEvery === 0 && (
                    <text
                      x={k === bars.length - 1 ? Math.min(innerW, xs[k]! + bw / 2) : xs[k]}
                      y={innerH + 14}
                      textAnchor={k === bars.length - 1 ? 'end' : 'middle'}
                      fontSize={11}
                      fill={MUTED}
                    >
                      {b.tick}
                    </text>
                  )}
                </g>
              );
            })}
          </g>
        </svg>
      )}
    </div>
  );
}

/** A tiny trend line for list rows: no axes, the last point dotted. */
export function Sparkline({ values, width = 72, height = 28 }: { values: number[]; width?: number; height?: number }) {
  if (values.length < 2) return <span style={{ width }} aria-hidden />;
  const min = Math.min(...values);
  const max = Math.max(...values);
  const sx = (k: number) => 4 + (k / (values.length - 1)) * (width - 8);
  const sy = (v: number) => 4 + (max === min ? (height - 8) / 2 : (1 - (v - min) / (max - min)) * (height - 8));
  const d = values.map((v, k) => `${k ? 'L' : 'M'}${sx(k).toFixed(1)},${sy(v).toFixed(1)}`).join('');
  return (
    <svg width={width} height={height} aria-hidden className="shrink-0">
      <path d={d} fill="none" stroke={ACCENT} strokeWidth={2} strokeLinejoin="round" strokeLinecap="round" />
      <circle cx={sx(values.length - 1)} cy={sy(values[values.length - 1]!)} r={3} fill={ACCENT} />
    </svg>
  );
}
