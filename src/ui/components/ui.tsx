import { useEffect, useRef, useState, type ReactNode, type PointerEvent as RPointerEvent } from 'react';
import { createPortal } from 'react-dom';
import { cx, fmtNum } from '../format';
import { dismissToast, showToast, useToast } from '../toast';
import { go, type Route, useRoute } from '../router';

type Variant = 'primary' | 'secondary' | 'ghost' | 'danger' | 'hit';

export function Button({
  children,
  onClick,
  variant = 'secondary',
  className,
  disabled,
  size = 'md',
  label,
}: {
  children: ReactNode;
  onClick?: () => void;
  variant?: Variant;
  className?: string;
  disabled?: boolean;
  size?: 'sm' | 'md' | 'lg';
  label?: string;
}) {
  const styles: Record<Variant, string> = {
    primary: 'bg-ink text-on-ink active:bg-ink-pressed',
    hit: 'bg-hit text-on-hit active:brightness-90',
    secondary: 'bg-raised text-ink border border-line active:bg-pressed',
    ghost: 'text-ink active:bg-raised',
    danger: 'bg-raised text-bad border border-bad-line active:bg-bad-pressed',
  };
  const sizes = { sm: 'h-10 px-3 text-sm', md: 'h-12 px-4 text-base', lg: 'h-16 px-5 text-xl' };
  return (
    <button
      type="button"
      aria-label={label}
      disabled={disabled}
      onClick={onClick}
      className={cx('rounded-xl font-semibold disabled:opacity-40', styles[variant], sizes[size], className)}
    >
      {children}
    </button>
  );
}

/** `back`: where the back arrow goes; `onBack` instead for a step within one screen. */
export function Header({ title, sub, back, onBack, right, below }: { title: string; sub?: ReactNode; back?: Route; onBack?: () => void; right?: ReactNode; below?: ReactNode }) {
  return (
    <header className="pt-safe sticky top-0 z-20 short:static border-b border-line bg-base/95 px-4 pb-3 backdrop-blur">
      <div className="flex min-h-12 items-center gap-2">
        {(back || onBack) && (
          <button type="button" aria-label="back" onClick={() => (onBack ? onBack() : history.length > 1 ? history.back() : go(back!, true))} className="-ml-2 h-12 w-10 text-3xl leading-none text-dim">
            ‹
          </button>
        )}
        <div className="min-w-0 flex-1">
          <h1 className="truncate text-2xl font-bold">{title}</h1>
          {sub && <div className="truncate text-sm text-dim">{sub}</div>}
        </div>
        {right}
      </div>
      {below && <div className="-mx-4 -mb-3 mt-2">{below}</div>}
    </header>
  );
}

/**
 * Render on the body so a backdrop filter on an ancestor such as the sticky header
 * cannot trap the fixed overlay. It stops short of the notch or Dynamic Island.
 */
export function BottomSheet({ open, onClose, title, children }: { open: boolean; onClose: () => void; title: string; children: ReactNode }) {
  const sheet = useRef<HTMLDivElement>(null);
  useEffect(() => {
    if (!open) return;
    const onKey = (e: KeyboardEvent) => {
      if (e.key !== 'Escape' || e.defaultPrevented) return;
      // A how-to can cover a partially filled exercise form. Only the last
      // portal in paint order should handle this keypress.
      const dialogs = document.querySelectorAll('[role="dialog"][aria-modal="true"]');
      if (dialogs[dialogs.length - 1] !== sheet.current) return;
      e.preventDefault();
      onClose();
    };
    window.addEventListener('keydown', onKey);
    return () => window.removeEventListener('keydown', onKey);
  }, [open, onClose]);
  if (!open) return null;
  return createPortal(
    <div ref={sheet} className="fixed inset-0 z-50 flex flex-col justify-end" role="dialog" aria-modal="true" aria-label={title}>
      <button type="button" aria-label="close" className="absolute inset-0 bg-scrim" onClick={onClose} />
      <div className="sheet-max pb-safe relative overflow-y-auto overscroll-contain rounded-t-3xl border-t border-line bg-panel px-4 pt-3">
        <div className="mx-auto mb-3 h-1.5 w-12 rounded-full bg-line" />
        <h2 className="mb-4 text-xl font-bold">{title}</h2>
        <div className="flex flex-col gap-3 pb-4">{children}</div>
      </div>
    </div>,
    document.body,
  );
}

const parseNum = (s: string): number | undefined => {
  const n = Number(s.replace(',', '.'));
  return s.trim() === '' || !Number.isFinite(n) ? undefined : n;
};

export function NumberInput({
  value,
  onChange,
  label,
  className,
  placeholder,
}: {
  value: number | undefined;
  onChange: (v: number | undefined) => void;
  label: string;
  className?: string;
  placeholder?: string;
}) {
  const shown = value === undefined ? '' : fmtNum(value);
  const [text, setText] = useState(shown);
  const [followed, setFollowed] = useState(value);
  // Follow outside changes (steppers, resets) without fighting what's being typed. While rendering,
  // not in an effect: that changes the field a moment after the rest of the screen and drops the
  // selection, so a number typed just then was added to the old one.
  if (!Object.is(value, followed)) {
    setFollowed(value);
    if (parseNum(text) !== value) setText(shown);
  }
  return (
    <input
      aria-label={label}
      inputMode="decimal"
      placeholder={placeholder}
      value={text}
      onFocus={(e) => e.currentTarget.select()}
      onChange={(e) => {
        setText(e.target.value);
        onChange(parseNum(e.target.value));
      }}
      className={cx('min-w-0 rounded-xl border border-line bg-base text-center font-bold tabular-nums outline-none focus:border-ink', className)}
    />
  );
}

export function Stepper({
  label,
  value,
  onChange,
  step,
  min = 0,
  suffix,
}: {
  label: string;
  value: number;
  onChange: (v: number) => void;
  step: number;
  min?: number;
  suffix?: string;
}) {
  const set = (v: number) => onChange(Math.max(min, Math.round(v * 100) / 100));
  return (
    <div>
      <div className="mb-1 text-sm font-semibold uppercase tracking-wide text-dim">
        {label}
        {suffix && <span className="normal-case"> ({suffix})</span>}
      </div>
      <div className="flex items-stretch gap-2 narrow:flex-wrap">
        <button type="button" aria-label={`decrease ${label}`} onClick={() => set(value - step)} className="h-16 w-16 shrink-0 rounded-xl border border-line bg-raised text-3xl font-bold active:bg-pressed narrow:flex-1">
          −
        </button>
        <NumberInput label={label} value={value} onChange={(v) => set(v ?? 0)} className="h-16 flex-1 text-3xl narrow:order-first narrow:basis-full" />
        <button type="button" aria-label={`increase ${label}`} onClick={() => set(value + step)} className="h-16 w-16 shrink-0 rounded-xl border border-line bg-raised text-3xl font-bold active:bg-pressed narrow:flex-1">
          +
        </button>
      </div>
    </div>
  );
}

export function Field({ label, children }: { label: string; children: ReactNode }) {
  return (
    <label className="flex flex-col gap-1">
      <span className="text-sm font-semibold uppercase tracking-wide text-dim">{label}</span>
      {children}
    </label>
  );
}

export const inputCls = 'h-12 rounded-xl border border-line bg-base px-3 outline-none focus:border-ink';

export function Segmented<T extends string>({ value, options, onChange, label }: { value: T; options: { value: T; label: string }[]; onChange: (v: T) => void; label: string }) {
  return (
    <div role="radiogroup" aria-label={label} className="flex rounded-xl border border-line bg-base p-1">
      {options.map((o) => (
        <button
          key={o.value}
          type="button"
          role="radio"
          aria-checked={o.value === value}
          onClick={() => onChange(o.value)}
          className={cx('h-10 flex-1 rounded-lg text-sm font-semibold', o.value === value ? 'bg-ink text-on-ink' : 'text-dim')}
        >
          {o.label}
        </button>
      ))}
    </div>
  );
}

export function Toaster() {
  const toast = useToast();
  if (!toast) return null;
  return (
    <div className="pointer-events-none fixed inset-x-0 bottom-36 z-40 flex justify-center px-4" role="status">
      <div className="pointer-events-auto flex w-full max-w-md items-center gap-3 rounded-2xl border border-line bg-raised px-4 py-3 shadow-xl">
        <span className="flex-1">{toast.message}</span>
        {toast.undo && (
          <button
            type="button"
            className="h-10 rounded-lg px-3 font-bold text-hit"
            onClick={() => {
              const u = toast.undo;
              dismissToast();
              void u?.().catch((error: unknown) => {
                showToast(error instanceof Error ? error.message : 'could not undo this change');
              });
            }}
          >
            undo
          </button>
        )}
        {toast.action && (
          <button type="button" className="h-10 rounded-lg px-3 font-bold text-hit" onClick={toast.action.run}>
            {toast.action.label}
          </button>
        )}
      </div>
    </div>
  );
}

export function TabBar() {
  const r = useRoute();
  const tabs: { label: string; route: Route; active: boolean }[] = [
    { label: 'workout', route: { name: 'today' }, active: !['progress', 'exercise', 'calendar', 'workout', 'account'].includes(r.name) },
    { label: 'progress', route: { name: 'progress' }, active: r.name === 'progress' || r.name === 'exercise' },
    { label: 'calendar', route: { name: 'calendar' }, active: r.name === 'calendar' || r.name === 'workout' },
    { label: 'account', route: { name: 'account' }, active: r.name === 'account' },
  ];
  return (
    <nav className="pb-safe fixed inset-x-0 bottom-0 z-30 border-t border-line bg-base">
      <div className="mx-auto flex max-w-md">
        {tabs.map((t) => (
          <button
            key={t.label}
            type="button"
            onClick={() => go(t.route)}
            aria-current={t.active ? 'page' : undefined}
            className={cx('h-16 flex-1 text-base font-bold narrow:text-[5vw]', t.active ? 'text-ink' : 'text-faint')}
          >
            {t.label}
          </button>
        ))}
      </div>
    </nav>
  );
}

/** Drag-to-reorder by a handle. Works with touch and mouse via pointer events. */
export function ReorderList<T extends { id: string }>({
  items: propItems,
  onReorder,
  render,
  locked,
}: {
  items: T[];
  onReorder: (ids: string[]) => void;
  render: (item: T) => ReactNode;
  /** Read-only: no drag handles. */
  locked?: boolean;
}) {
  const refs = useRef(new Map<string, HTMLElement>());
  // Show the dropped order right away, until the saved order arrives from the db.
  const [pending, setPending] = useState<string[] | null>(null);
  const propKey = propItems.map((i) => i.id).join();
  useEffect(() => setPending(null), [propKey]);
  const items = pending ? pending.flatMap((id) => propItems.filter((i) => i.id === id)) : propItems;
  const [drag, setDrag] = useState<{ index: number; startY: number; dy: number; rects: DOMRect[] } | null>(null);

  const targetIndex = (d: NonNullable<typeof drag>): number => {
    const me = d.rects[d.index];
    if (!me) return d.index;
    const center = me.top + me.height / 2 + d.dy;
    let t = 0;
    d.rects.forEach((r, i) => {
      if (i !== d.index && r.top + r.height / 2 < center) t++;
    });
    return t;
  };

  const onDown = (index: number) => (e: RPointerEvent<HTMLButtonElement>) => {
    e.currentTarget.setPointerCapture(e.pointerId);
    const rects = items.map((it) => refs.current.get(it.id)?.getBoundingClientRect() ?? new DOMRect());
    setDrag({ index, startY: e.clientY, dy: 0, rects });
  };
  const onMove = (e: RPointerEvent<HTMLButtonElement>) => {
    if (drag) setDrag({ ...drag, dy: e.clientY - drag.startY });
  };
  const onUp = () => {
    if (!drag) return;
    const to = targetIndex(drag);
    setDrag(null);
    if (to === drag.index) return;
    const ids = items.map((i) => i.id);
    const [moved] = ids.splice(drag.index, 1);
    if (moved !== undefined) ids.splice(to, 0, moved);
    setPending(ids);
    onReorder(ids);
  };

  const to = drag ? targetIndex(drag) : -1;
  const h = drag ? (drag.rects[drag.index]?.height ?? 0) + 8 : 0;
  return (
    <ul className="flex flex-col gap-2">
      {items.map((item, i) => {
        let y = 0;
        if (drag) {
          if (i === drag.index) y = drag.dy;
          else if (drag.index < i && i <= to) y = -h;
          else if (to <= i && i < drag.index) y = h;
        }
        const dragging = drag?.index === i;
        return (
          <li
            key={item.id}
            ref={(el) => {
              if (el) refs.current.set(item.id, el);
              else refs.current.delete(item.id);
            }}
            style={{ transform: `translateY(${y}px)`, transition: dragging ? 'none' : 'transform 150ms' }}
            className={cx('flex items-stretch rounded-2xl border border-line bg-panel', dragging && 'relative z-10 shadow-2xl ring-2 ring-ink')}
          >
            {locked ? (
              <span className="w-4 shrink-0" />
            ) : (
            <button
              type="button"
              aria-label="drag to reorder"
              onPointerDown={onDown(i)}
              onPointerMove={onMove}
              onPointerUp={onUp}
              onPointerCancel={() => setDrag(null)}
              className="w-12 shrink-0 touch-none text-xl text-dim"
            >
              ⠿
            </button>
            )}
            <div className="min-w-0 flex-1">{render(item)}</div>
          </li>
        );
      })}
    </ul>
  );
}

export function Empty({ children }: { children: ReactNode }) {
  return <div className="rounded-2xl border border-dashed border-line p-6 text-center text-dim">{children}</div>;
}

/** A section that folds open. `title` names the toggle; `meta` sits beside it. */
export function Accordion({ title, meta, defaultOpen = false, children }: { title: string; meta?: ReactNode; defaultOpen?: boolean; children: ReactNode }) {
  const [open, setOpen] = useState(defaultOpen);
  return (
    <section className="flex flex-col gap-2">
      <button type="button" aria-expanded={open} onClick={() => setOpen(!open)} className="flex min-h-11 items-center gap-2 text-left">
        <span className="flex-1 text-lg font-bold">{title}</span>
        {meta && <span className="text-sm text-dim">{meta}</span>}
        <span aria-hidden className={cx('text-xl text-dim transition-transform', open && 'rotate-180')}>
          ⌄
        </span>
      </button>
      {open && children}
    </section>
  );
}
