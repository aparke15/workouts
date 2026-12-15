import type { ReactNode } from 'react';
import { progressionIn } from '../../db/templates';
import { describeBlock, type IntervalTimer } from '../../domain/intervals';
import type { Equipment } from '../../domain/library';
import { SIDE, perSideOf } from '../../domain/perSide';
import { formatSeconds } from '../../domain/repRange';
import { groupMoves, type TemplateMove } from '../../domain/templateInfo';
import type { Unit } from '../../domain/types';
import { cx, fmtProgression } from '../format';

/* What the program and workout template pickers share: filter chips, cards and what's in a template. */

/** A row of filter chips that scrolls sideways. Each turns on or off; the caller makes a group pick one. */
export function FilterChips({ label, chips }: { label: string; chips: { label: string; on: boolean; toggle: () => void }[] }) {
  return (
    <div role="group" aria-label={label} className="no-scrollbar -mx-4 flex gap-2 overflow-x-auto px-4 md:flex-wrap">
      {chips.map((c) => (
        <button
          key={c.label}
          type="button"
          aria-pressed={c.on}
          onClick={c.toggle}
          className={cx('h-11 shrink-0 rounded-full border px-4 text-sm font-semibold', c.on ? 'border-ink bg-ink text-on-ink' : 'border-line bg-panel text-ink')}
        >
          {c.label}
        </button>
      ))}
    </div>
  );
}

export function TemplateSection({ title, children }: { title: string; children: ReactNode }) {
  return (
    <section aria-label={title} className="flex flex-col gap-2">
      <div className="text-sm font-semibold uppercase tracking-wide text-dim">{title}</div>
      {children}
    </section>
  );
}

/** Tapping the card picks it. With `onInfo`, a button beside it shows what's in it. */
export function TemplateCard({ title, meta, summary, picked, onPick, onInfo }: { title: string; meta: string; summary?: string; picked?: boolean; onPick: () => void; onInfo?: () => void }) {
  return (
    <li className={cx('flex rounded-2xl border bg-panel', picked ? 'border-hit' : 'border-line')}>
      <button type="button" aria-pressed={picked} onClick={onPick} className="min-w-0 flex-1 p-4 text-left">
        <span className="block text-lg font-bold">{title}</span>
        <span className="block text-sm">{meta}</span>
        {summary && <span className="line-clamp-2 text-sm text-dim">{summary}</span>}
      </button>
      {onInfo && (
        <button type="button" aria-label={`what's in ${title}`} onClick={onInfo} className="m-1 h-11 w-11 shrink-0 rounded-xl text-xl text-dim active:bg-raised">
          ⓘ
        </button>
      )}
    </li>
  );
}

const timerText = (t: IntervalTimer): string => `${t.blocks.map(describeBlock).join(' · ')}${t.repeat > 1 ? ` · ${t.repeat} times through` : ''}`;

/** "3 × 8-12 / side · double progression, +5 lb · rest 1:30". One-offs have no weeks, so no progression. */
function moveText(x: TemplateMove, unit: Unit, oneOff: boolean): string {
  if (x.metric === 'interval') return x.timer ? timerText(x.timer) : 'timer';
  return [
    `${x.defaultSets} × ${x.repRange}${perSideOf(x).amount ? SIDE : ''}`,
    !oneOff && x.progression.type !== 'none' && fmtProgression(progressionIn(x.progression, unit)),
    x.restSeconds > 0 && `rest ${formatSeconds(x.restSeconds)}`,
  ]
    .filter(Boolean)
    .join(' · ');
}

export interface TemplateContentsProps {
  summary: string;
  about?: string;
  equipment: Equipment[];
  /** A one-off workout is one day with no name of its own. */
  days: { name?: string; notes?: string; exercises?: TemplateMove[] }[];
  unit: Unit;
}

/** Inside "what's in it": what it's for, how to run it, what it needs, and every exercise. */
export function TemplateContents({ summary, about, equipment, days, unit }: TemplateContentsProps) {
  const needs = equipment.filter((q) => q !== 'bodyweight');
  return (
    <>
      <p>{summary}</p>
      {about && <p className="text-dim">{about}</p>}
      <p className="text-sm text-dim">{needs.length > 0 ? `you need: ${needs.join(', ')}` : 'no equipment needed'}</p>
      {days.map((d, i) => (
        <section key={d.name ?? i} aria-label={d.name ?? 'exercises'}>
          {d.name && <h3 className="font-bold">{d.name}</h3>}
          {d.notes && <p className="text-sm text-dim">{d.notes}</p>}
          <ul className="flex flex-col">
            {groupMoves(d.exercises ?? []).map((group, g) => (
              <li key={g} className={cx('flex flex-col gap-2 py-2', group.length > 1 && 'my-1 border-l-2 border-line pl-3')}>
                {group.length > 1 && <span className="text-xs font-semibold uppercase tracking-wide text-dim">superset</span>}
                {group.map((x) => (
                  <div key={x.name}>
                    <div className="font-semibold">{x.name}</div>
                    <div className="text-sm text-dim">{moveText(x, unit, d.name === undefined)}</div>
                    {x.notes && <div className="text-sm text-dim">{x.notes}</div>}
                  </div>
                ))}
              </li>
            ))}
          </ul>
        </section>
      ))}
      <p className="text-sm text-dim">stop if something hurts, and check with a professional if you're unsure.</p>
    </>
  );
}
