import { useState } from 'react';
import { updateAccountSettings } from '../../db/account';
import { isMarkEmoji } from '../../domain/validate';
import { MARK_COLORS, type CalendarMark, type Unit } from '../../domain/types';
import { useSyncStatus } from '../../sync/status';
import { cx } from '../format';
import { run, useAccountSettings } from '../hooks';
import { Mark } from '../screens/Calendar';
import { Button, Segmented, inputCls } from './ui';
import { CountdownSetting } from '../screens/Timers';
import { BUILT_IN_THEMES, checkCustomTheme, customFrom, customTokens, type CustomTheme, type ThemeName } from '../../domain/theme';

const EMOJI = ['💪', '🔥', '✅', '⭐', '🏋️', '🏃'];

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
      className={cx('flex h-11 w-11 items-center justify-center rounded-xl border', sameMark(mark, s.mark) ? 'border-ink bg-raised' : 'border-line')}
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

      <div className="flex flex-col gap-1.5">
        <span className="text-sm font-semibold">workout days on the calendar</span>
        <div role="group" aria-label="calendar mark" className="flex flex-wrap gap-2">
          {MARK_COLORS.map((color) => swatch({ kind: 'color', color }, `${color} dot`, <Mark count={1} mark={{ kind: 'color', color }} />))}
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

/** A small sample of a theme: page, a card, text and the accent. */
function Sample({ base, panel, ink, accent }: { base: string; panel: string; ink: string; accent: string }) {
  return (
    <span aria-hidden className="flex h-12 w-full items-center gap-1.5 rounded-lg border border-line p-1.5" style={{ background: base }}>
      <span className="flex h-full flex-1 items-center justify-center rounded-md text-sm font-bold" style={{ background: panel, color: ink }}>
        Aa
      </span>
      <span className="h-3 w-3 shrink-0 rounded-full" style={{ background: accent }} />
    </span>
  );
}

/** The app's colors: follow the phone, one of the built-in themes, or your own. */
function ThemePicker({ theme, custom }: { theme: ThemeName; custom?: CustomTheme }) {
  const [editing, setEditing] = useState(false);
  const save = (patch: Parameters<typeof updateAccountSettings>[0]) => run(updateAccountSettings(patch));
  const tile = (id: ThemeName, label: string, sample: React.ReactNode, onClick: () => void) => (
    <button
      key={id}
      type="button"
      aria-label={`${label} theme`}
      aria-pressed={theme === id}
      onClick={onClick}
      className={cx('flex flex-col items-stretch gap-1 rounded-xl border p-1.5 text-xs font-semibold', theme === id ? 'border-ink bg-raised' : 'border-line')}
    >
      {sample}
      <span>{label}</span>
    </button>
  );
  const midnight = BUILT_IN_THEMES[0];
  const paper = BUILT_IN_THEMES[3];
  return (
    <div className="flex flex-col gap-1.5">
      <span className="text-sm font-semibold">theme</span>
      <div role="group" aria-label="theme" className="grid grid-cols-3 gap-2">
        {tile(
          'system',
          'system',
          <span className="flex gap-1">
            <Sample {...midnight} />
            <Sample {...paper} />
          </span>,
          () => save({ theme: 'system' }),
        )}
        {BUILT_IN_THEMES.map((t) => tile(t.id, t.label, <Sample {...t} />, () => save({ theme: t.id })))}
        {custom &&
          tile('custom', 'custom', <Sample base={custom.base} panel={customTokens(custom).panel!} ink={custom.ink} accent={custom.accent} />, () => save({ theme: 'custom' }))}
      </div>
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
      <div className="flex flex-wrap gap-1.5">
        <span className="w-full text-xs text-dim">start from</span>
        {BUILT_IN_THEMES.map((b) => (
          <button key={b.id} type="button" onClick={() => setT(customFrom(b.id))} className="rounded-full border border-line px-3 py-1 text-xs font-semibold">
            {b.label}
          </button>
        ))}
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
