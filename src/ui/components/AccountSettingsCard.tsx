import { useEffect, useState } from 'react';
import { updateAccountSettings } from '../../db/account';
import { isMarkEmoji } from '../../domain/validate';
import { MARK_COLORS, type CalendarMark, type MarkColor, type Unit } from '../../domain/types';
import { useSyncStatus } from '../../sync/status';
import { cx } from '../format';
import { run, useAccountSettings } from '../hooks';
import { Mark } from '../screens/Calendar';
import { BottomSheet, Button, Segmented, inputCls } from './ui';
import { CountdownSetting } from '../screens/Timers';
import { PlatesSetting } from './PlatesSetting';
import { BUILT_IN_THEMES, checkCustomTheme, customFrom, customTokens, schemeOf, type BuiltInTheme, type CustomTheme, type ThemeName } from '../../domain/theme';

const EMOJI = ['💪', '🔥', '✅', '⭐', '🏋️', '🏃'];

/** Dots named for what they show; the rest by their color. */
const DOT_NAME: Partial<Record<MarkColor, string>> = { accent: 'theme accent', white: 'text color' };

const sameMark = (a: CalendarMark, b: CalendarMark) => JSON.stringify(a) === JSON.stringify(b);

/** Account settings: units for new exercises and weigh-ins, the calendar mark, the workout tab's view. */
export function AccountSettingsCard() {
  const s = useAccountSettings();
  const signedIn = !!useSyncStatus().email;
  const [own, setOwn] = useState('');
  if (!s) return null;
  const save = (patch: Parameters<typeof updateAccountSettings>[0]) => run(updateAccountSettings(patch));
  const swatch = (mark: CalendarMark, label: string, body: React.ReactNode) => (
    <button
      key={label}
      type="button"
      aria-label={label}
      aria-pressed={sameMark(mark, s.mark)}
      onClick={() => save({ mark })}
      className={cx('flex h-10 w-10 items-center justify-center rounded-xl border', sameMark(mark, s.mark) ? 'border-ink bg-raised' : 'border-line')}
    >
      {body}
    </button>
  );
  return (
    <section aria-label="settings" className="flex flex-col gap-4">
      <div>
        <div className="text-sm font-semibold uppercase tracking-wide text-dim">settings</div>
        <p className="text-sm text-dim">{signedIn ? 'saved to your account, on every phone you sign in on.' : 'saved on this phone.'}</p>
      </div>

      <ThemePicker theme={s.theme} custom={s.customTheme} />

      <div className="flex flex-col gap-1.5">
        <span className="text-sm font-semibold">units</span>
        <Segmented<Unit>
          label="units"
          value={s.unit}
          onChange={(unit) => save({ unit })}
          options={[
            { value: 'lb', label: 'lb' },
            { value: 'kg', label: 'kg' },
          ]}
        />
        <span className="text-xs text-dim">for new exercises and weigh-ins. each exercise keeps the unit it has.</span>
      </div>

      <PlatesSetting />

      <div className="flex flex-col gap-1.5">
        <span className="text-sm font-semibold">workout days on the calendar</span>
        <div role="group" aria-label="calendar mark" className="flex flex-wrap gap-2">
          {MARK_COLORS.map((color) => swatch({ kind: 'color', color }, `${DOT_NAME[color] ?? color} dot`, <Mark count={1} mark={{ kind: 'color', color }} />))}
          {EMOJI.map((emoji) => swatch({ kind: 'emoji', emoji }, emoji, <span className="text-xl">{emoji}</span>))}
        </div>
        <div className="flex gap-2">
          <input
            className={cx(inputCls, 'min-w-0 flex-1')}
            aria-label="your own emoji"
            placeholder="or type an emoji"
            value={own}
            onChange={(e) => setOwn(e.target.value.trim())}
          />
          <button
            type="button"
            disabled={!isMarkEmoji(own)}
            onClick={() => {
              save({ mark: { kind: 'emoji', emoji: own } });
              setOwn('');
            }}
            className="rounded-xl border border-line px-4 font-semibold disabled:opacity-30"
          >
            use it
          </button>
        </div>
      </div>

      <CountdownSetting />

      <div className="flex flex-col gap-1.5">
        <span className="text-sm font-semibold">with several active programs, the workout tab shows</span>
        <Segmented<'programs' | 'combined'>
          label="workout tab"
          value={s.workoutView}
          onChange={(workoutView) => save({ workoutView })}
          options={[
            { value: 'programs', label: 'by program' },
            { value: 'combined', label: 'combined' },
          ]}
        />
      </div>
    </section>
  );
}

/**
 * A theme in miniature: the page, a card on it with text, and a bar of the accent. Small, but
 * enough to tell light from dark, warm from cool, and which accent it has.
 */
function Swatch({ base, panel, ink, accent }: { base: string; panel: string; ink: string; accent: string }) {
  return (
    <span aria-hidden className="flex h-7 w-12 shrink-0 items-stretch gap-[3px] rounded-md border border-line p-[3px]" style={{ background: base }}>
      <span className="flex flex-1 items-center justify-center rounded-[3px] text-[11px] font-bold leading-none" style={{ background: panel, color: ink }}>
        Aa
      </span>
      <span className="w-1.5 rounded-full" style={{ background: accent }} />
    </span>
  );
}

/** "system": half the dark default, half the light one. */
function SystemSwatch() {
  const half = (id: BuiltInTheme) => {
    const t = BUILT_IN_THEMES.find((x) => x.id === id)!;
    return (
      <span className="flex flex-1 items-center justify-center gap-0.5 text-[11px] font-bold leading-none" style={{ background: t.base, color: t.ink }}>
        A<span className="h-2.5 w-1 rounded-full" style={{ background: t.accent }} />
      </span>
    );
  };
  return (
    <span aria-hidden className="flex h-7 w-12 shrink-0 overflow-hidden rounded-md border border-line">
      {half('midnight')}
      {half('paper')}
    </span>
  );
}

/** The app's colors: follow the phone, one of the built-in themes, or your own. */
function ThemePicker({ theme, custom }: { theme: ThemeName; custom?: CustomTheme }) {
  const [editing, setEditing] = useState(false);
  const [choosing, setChoosing] = useState(false);
  const save = (patch: Parameters<typeof updateAccountSettings>[0]) => run(updateAccountSettings(patch));
  const built = BUILT_IN_THEMES.find((t) => t.id === theme);
  const customSwatch = custom && <Swatch base={custom.base} panel={customTokens(custom).panel!} ink={custom.ink} accent={custom.accent} />;
  const [current, swatch, sub] =
    theme === 'system'
      ? ['system', <SystemSwatch />, 'follows your phone: midnight or paper']
      : theme === 'custom' && custom
        ? ['custom', customSwatch, 'your own colors']
        : [built?.label ?? theme, built && <Swatch {...built} />, built?.scheme ?? ''];
  return (
    <div className="flex flex-col gap-1.5">
      <span className="text-sm font-semibold">theme</span>
      <button
        type="button"
        aria-label={`theme: ${current}. change it`}
        onClick={() => setChoosing(true)}
        className="flex items-center gap-3 rounded-xl border border-line bg-base py-2 pl-2 pr-3 text-left active:bg-pressed"
      >
        {swatch}
        <span className="min-w-0 flex-1">
          <span className="block truncate font-semibold">{current}</span>
          <span className="block truncate text-xs text-dim">{sub}</span>
        </span>
        <span className="text-sm font-semibold text-dim">change ›</span>
      </button>
      <ThemeSheet open={choosing} onClose={() => setChoosing(false)} theme={theme} custom={custom} customSwatch={customSwatch} onPick={(t) => save({ theme: t })} />
      {editing ? (
        <CustomThemeEditor
          initial={custom ?? customFrom(theme === 'system' || theme === 'custom' ? 'midnight' : theme)}
          onDone={(t) => {
            if (t) save({ theme: 'custom', customTheme: t });
            setEditing(false);
          }}
        />
      ) : (
        <Button size="sm" variant="ghost" onClick={() => setEditing(true)}>
          {custom ? 'edit your own theme' : 'make your own theme'}
        </Button>
      )}
    </div>
  );
}

/**
 * Every theme, dark or light at a time (it opens on the kind in use). A pick applies at once, so
 * the page behind shows it; the sheet stays open to try another.
 */
function ThemeSheet({
  open,
  onClose,
  theme,
  custom,
  customSwatch,
  onPick,
}: {
  open: boolean;
  onClose: () => void;
  theme: ThemeName;
  custom?: CustomTheme;
  customSwatch: React.ReactNode;
  onPick: (t: ThemeName) => void;
}) {
  const inUse = BUILT_IN_THEMES.find((t) => t.id === theme)?.scheme ?? (theme === 'custom' && custom ? schemeOf(custom.base) : 'dark');
  const [scheme, setScheme] = useState<'dark' | 'light'>(inUse);
  useEffect(() => {
    if (open) setScheme(inUse);
    // Only on opening: after that the tabs are the person's.
  }, [open]);
  const row = (id: ThemeName, label: string, swatch: React.ReactNode) => (
    <button
      key={id}
      type="button"
      aria-label={`${label} theme`}
      aria-pressed={theme === id}
      onClick={() => onPick(id)}
      className={cx(
        'flex min-w-0 items-center gap-2 rounded-xl border py-1.5 pl-1.5 pr-2 text-left text-sm font-semibold active:bg-pressed',
        theme === id ? 'border-ink bg-raised' : 'border-line bg-base',
      )}
    >
      {swatch}
      <span className="min-w-0 flex-1 truncate">{label}</span>
      {theme === id && <span aria-hidden>✓</span>}
    </button>
  );
  return (
    <BottomSheet open={open} onClose={onClose} title="theme">
      <div role="group" aria-label="themes" className="flex flex-col gap-3">
        <div className="grid grid-cols-2 gap-1.5">
          {row('system', 'system', <SystemSwatch />)}
          {custom && row('custom', 'custom', customSwatch)}
        </div>
        <Segmented<'dark' | 'light'>
          label="show"
          value={scheme}
          onChange={setScheme}
          options={[
            { value: 'dark', label: `dark (${BUILT_IN_THEMES.filter((t) => t.scheme === 'dark').length})` },
            { value: 'light', label: `light (${BUILT_IN_THEMES.filter((t) => t.scheme === 'light').length})` },
          ]}
        />
        <div className="grid grid-cols-2 gap-1.5">{BUILT_IN_THEMES.filter((t) => t.scheme === scheme).map((t) => row(t.id, t.label, <Swatch {...t} />))}</div>
      </div>
      <Button variant="primary" onClick={onClose}>
        done
      </Button>
    </BottomSheet>
  );
}

/** Three colors; everything else is worked out from them. Text and the accent must stay readable. */
function CustomThemeEditor({ initial, onDone }: { initial: CustomTheme; onDone: (t: CustomTheme | null) => void }) {
  const [t, setT] = useState(initial);
  const check = checkCustomTheme(t);
  const tokens = customTokens(t);
  const color = (key: keyof CustomTheme, label: string) => (
    <label className="flex items-center gap-3">
      <input
        type="color"
        aria-label={label}
        value={t[key]}
        onChange={(e) => setT({ ...t, [key]: e.target.value })}
        className="h-11 w-14 shrink-0 rounded-lg border border-line bg-base"
      />
      <span className="flex-1 font-semibold">{label}</span>
      <span className="font-mono text-sm text-dim">{t[key]}</span>
    </label>
  );
  return (
    <section aria-label="your own theme" className="flex flex-col gap-3 rounded-2xl border border-line bg-panel p-3">
      <div className="flex items-center gap-3">
        <span className="flex-1 text-sm text-dim">start from a theme</span>
        <select
          aria-label="start from a theme"
          className={cx(inputCls, 'w-auto')}
          value=""
          onChange={(e) => {
            const b = BUILT_IN_THEMES.find((x) => x.id === e.target.value);
            if (b) setT(customFrom(b.id));
          }}
        >
          <option value="" disabled>
            pick one…
          </option>
          {BUILT_IN_THEMES.map((b) => (
            <option key={b.id} value={b.id}>
              {b.label}
            </option>
          ))}
        </select>
      </div>
      {color('base', 'background')}
      {color('ink', 'text')}
      {color('accent', 'accent')}
      {/* What it looks like: a card, secondary text, a button, a goal hit. */}
      <div className="flex flex-col gap-2 rounded-xl p-3" style={{ background: t.base }}>
        <div className="rounded-lg p-3" style={{ background: tokens.panel, color: t.ink, border: `1px solid ${tokens.line}` }}>
          <div className="font-bold">strength a</div>
          <div className="text-sm" style={{ color: tokens.dim }}>
            strength · 6 exercises
          </div>
          <div className="mt-2 flex items-center gap-2">
            <span className="rounded-md px-2 py-1 text-sm font-semibold" style={{ background: t.ink, color: tokens['on-ink'] }}>
              start
            </span>
            <span className="rounded-md px-2 py-1 text-sm font-semibold" style={{ background: t.accent, color: tokens['on-hit'] }}>
              ✓ done
            </span>
          </div>
        </div>
      </div>
      <p className={cx('text-sm', check.ok ? 'text-dim' : 'font-semibold text-bad')} aria-live="polite">
        {check.ok ? `readable: text ${check.text.toFixed(1)}:1, accent ${check.accent.toFixed(1)}:1.` : check.problems.join(' ')}
      </p>
      <div className="grid grid-cols-2 gap-2">
        <Button variant="ghost" onClick={() => onDone(null)}>
          cancel
        </Button>
        <Button variant="primary" disabled={!check.ok} onClick={() => onDone(t)}>
          use this theme
        </Button>
      </div>
    </section>
  );
}
