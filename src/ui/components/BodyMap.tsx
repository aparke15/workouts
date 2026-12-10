import type { MouseEvent, ReactNode } from 'react';
import { BAND_LABELS, BAND_OPACITY, type Band, type Drawn, type Heat } from '../../domain/bodyMap';
import { BODY, HEAD, SHAPES, SHIN, type BodyShape } from '../bodyPaths';

/*
 * The body, front and back, its muscles shaded by the week's sets. Colors are theme tokens only.
 * A muscle with no sets is outlined; shaded ones are set apart by gaps in the card's color, as an
 * outline would vanish against the stronger shades (theme.test.ts checks both in every theme).
 *
 * Tapping picks a muscle. The small ones are under 44px, so each also catches taps a little
 * outside it: an invisible wide stroke, the smallest shape's on top. Every shape's own area is above
 * all of those, so a tap inside a muscle is never its neighbor's. The list reaches every muscle too.
 */

type View = BodyShape['view'];

const MIRROR = 'matrix(-1 0 0 1 100 0)';
const OUTLINE = { stroke: 'var(--color-dim)', strokeOpacity: 0.5 };
const GAP = { stroke: 'var(--color-panel)' };
/** Half of it is outside the shape. */
const HIT_REACH = 10;

/** A shape as drawn, and for one of a pair, its mirror image. */
function Sides({ pair, children }: { pair: boolean; children: ReactNode }) {
  return (
    <>
      {children}
      {pair && <g transform={MIRROR}>{children}</g>}
    </>
  );
}

function Path({ d, band = 0, line }: { d: string; band?: Band; line: number }) {
  return (
    <>
      <path d={d} fill="var(--color-raised)" />
      <path d={d} fill="var(--color-hit)" fillOpacity={BAND_OPACITY[band]} {...(band ? GAP : OUTLINE)} strokeWidth={line} vectorEffect="non-scaling-stroke" />
    </>
  );
}

/** A picked muscle's outline: ink, with a halo in the card's color, as ink alone is faint on the shade in some themes. */
function Picked({ d, line }: { d: string; line: number }) {
  return (
    <g fill="none" pointerEvents="none">
      <path d={d} stroke="var(--color-panel)" strokeWidth={line + 2} vectorEffect="non-scaling-stroke" />
      <path d={d} stroke="var(--color-ink)" strokeWidth={line} vectorEffect="non-scaling-stroke" />
    </g>
  );
}

function Figure({ view, band, picked, onPick, box = '0 0 100 200', line = 1, className }: { view: View; band: (m: Drawn) => Band; picked?: Drawn | null; onPick?: (m: Drawn | null) => void; box?: string; line?: number; className: string }) {
  const shapes = SHAPES.filter((s) => s.view === view);
  // One handler for the figure: what was tapped says whether it's a muscle or empty space.
  const tap = onPick && ((e: MouseEvent<SVGSVGElement>) => onPick((e.target as Element).closest<SVGElement>('[data-pick]')?.dataset.pick as Drawn | undefined ?? null));
  return (
    <svg viewBox={box} aria-hidden className={`forced-color-adjust-none ${className}`} onClick={tap}>
      <Path d={BODY} line={line} />
      <Path d={HEAD} line={line} />
      {view === 'front' && (
        <Sides pair>
          <Path d={SHIN} line={line} />
        </Sides>
      )}
      {shapes.map((s) => (
        <g key={s.id} data-muscle={s.muscle} data-band={band(s.muscle)} data-shape={s.id} data-at={s.at.join(',')}>
          <Sides pair={s.pair}>
            <Path d={s.d} band={band(s.muscle)} line={line} />
          </Sides>
        </g>
      ))}
      {onPick &&
        (['stroke', 'fill'] as const).map((part) =>
          shapes.map((s) => (
            <Sides key={`${part} ${s.id}`} pair={s.pair}>
              <path d={s.d} data-pick={s.muscle} fill="transparent" stroke="transparent" strokeWidth={HIT_REACH} vectorEffect="non-scaling-stroke" pointerEvents={part} />
            </Sides>
          )),
        )}
      {picked &&
        shapes
          .filter((s) => s.muscle === picked)
          .map((s) => (
            <Sides key={s.id} pair={s.pair}>
              <Picked d={s.d} line={2} />
            </Sides>
          ))}
    </svg>
  );
}

/**
 * Both figures and what the shades mean. `label` says it in words (see bodySummary) and `readout`
 * is the line above, which says what is picked. Tapping a muscle calls `onPick` with it, and
 * tapping anywhere else on a figure with null.
 */
export function BodyMap({ heat, picked, onPick, label, readout }: { heat: readonly Heat[]; picked: Drawn | null; onPick: (m: Drawn | null) => void; label: string; readout: string }) {
  const bands = new Map(heat.map((h) => [h.muscle, h.band]));
  const band = (m: Drawn) => bands.get(m) ?? 0;
  return (
    <div className="flex flex-col gap-3 rounded-2xl border border-line bg-panel p-4">
      {/* Outside the image, as an image hides what's in it from screen readers. */}
      <p aria-live="polite" className="min-h-6 truncate text-center text-sm font-semibold">
        {readout}
      </p>
      <div role="img" aria-label={label} className="mx-auto grid w-full max-w-[360px] grid-cols-2 gap-2 text-center text-xs text-dim">
        {(['front', 'back'] as const).map((view) => (
          <div key={view}>
            <Figure view={view} band={band} picked={picked} onPick={onPick} className="w-full" />
            {view}
          </div>
        ))}
      </div>
      <div className="flex flex-wrap items-center justify-center gap-x-4 gap-y-1 text-xs text-dim">
        {BAND_LABELS.map((text, b) => (
          <span key={text} className="flex items-center gap-1.5">
            <svg viewBox="0 0 16 16" aria-hidden className="h-4 w-4 forced-color-adjust-none">
              <rect x="0.5" y="0.5" width="15" height="15" rx="4" fill="var(--color-raised)" {...OUTLINE} />
              <rect x="0.5" y="0.5" width="15" height="15" rx="4" fill="var(--color-hit)" fillOpacity={BAND_OPACITY[b]} />
            </svg>
            {text}
          </span>
        ))}
        <span>sets</span>
      </div>
    </div>
  );
}

const TORSO = '18 22 64 64';
const CORE = '20 49 60 60';
const HIPS = '26 82 48 48';
const THIGHS = '25 97 50 50';

/** Where on the body each muscle shows best, up close. */
const CLOSE_UP: Record<Drawn, [View, box: string]> = {
  chest: ['front', TORSO],
  'front delts': ['front', TORSO],
  'side delts': ['front', TORSO],
  'rear delts': ['back', TORSO],
  biceps: ['front', TORSO],
  triceps: ['back', TORSO],
  forearms: ['front', '54 64 44 44'],
  traps: ['back', TORSO],
  'upper back': ['back', TORSO],
  lats: ['back', TORSO],
  'lower back': ['back', CORE],
  abs: ['front', CORE],
  obliques: ['front', CORE],
  glutes: ['back', HIPS],
  quads: ['front', THIGHS],
  hamstrings: ['back', '25 106 50 50'],
  adductors: ['front', THIGHS],
  abductors: ['back', HIPS],
  calves: ['back', '24 144 52 52'],
};

/** A close-up of one muscle, to find it by. It says where, not how much, so it's always fully shaded. */
export function MuscleCloseUp({ muscle }: { muscle: Drawn }) {
  const [view, box] = CLOSE_UP[muscle];
  return <Figure view={view} box={box} band={(m) => (m === muscle ? 3 : 0)} line={0.5} className="h-14 w-14 shrink-0 rounded-xl" />;
}
