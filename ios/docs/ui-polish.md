# Final UI polish and theme adherence · #123

Keep Background, Text and Accent as the editor's defaults. The app can
derive most other colors from those three. The highest priority for an
optional Advanced section is separate Error and Warning colors. See
[the ranked recommendations](#where-three-colors-fall-short).

This review traces each screen's controls to the selected theme in source.
The desktop tests exercise the proposed color calculations. Swift
compilation, layout, rendering and accessibility still need the Mac checks
below. The saved format, web calculations, 26 presets and backups are
unchanged. Live sign-in and coaching remain gated.

The design review follows Apple's guidance on [visual hierarchy and
consistency](https://developer.apple.com/design/human-interface-guidelines/design-principles),
[color](https://developer.apple.com/design/human-interface-guidelines/color)
and [accessibility](https://developer.apple.com/design/human-interface-guidelines/accessibility).
The key checks are whether people can identify an action, tell states
apart without color, and read primary and secondary content at larger sizes.

## What changed

**One presentation step.** `ThemePresentation` (WorkoutDomain) takes the
web's tokens and returns the colors for the phone, including six additional
roles for text and system controls. Presets retain their original tokens.
When a custom theme misses a contrast target, only its displayed colors
change.

| Pair | Floor | What moves | Example (background, text, accent) |
| --- | --- | --- | --- |
| Text on cards | 4.5:1 | Card steps shorten, down to flat cards that keep their border | `#ffffff #767676 #949494`: text on a raised card was 3.99:1 |
| Secondary text on the page, cards and raised cards | 4.5:1 | Steps toward the text color | `#c00d4f #0cfece #ffffff`: passed on raised cards at 4.53:1, failed the page at 4.27:1 |
| Label on a pressed primary button | 3:1 | The pressed shade moves less | `#5401cb #15d11a #ffffff`: was 2.97:1 |
| Accent and warning as fills, icons, chart marks, large labels | 3:1 | Steps toward the text color | `#ffffff #767676 #949494`: accent on a card was 2.83:1 |
| Accent and warning as normal-sized text (`hitText`, `missText`) | 4.5:1 on the page and cards | Steps toward the text color, for text only | Sand, Cream, Parchment, Wheat (accent). Sand, Mist, Blush, Lilac, Wheat (warning) |
| Error text and delete buttons | 4.5:1 | Steps toward the text color, ending at the text color | `#777777 #000000 #ffffff`: the fixed red was 1.6:1 to 2.0:1 |
| A switch's white knob on its on color | 1.3:1 | The accent darkens | A white accent becomes `#cccccc` |
| The calendar's tint | 3:1 under white text and on the system's grey | A shade of the accent, or a neutral grey | Midnight's lime becomes a darker lime |
| Alert and menu buttons on the system's grey | 4.5:1 | Black or white replaces the text color | `#777777 #000000 #ffffff` shows dark sheets, so black text becomes white |
| Email and emoji prompts on rounded fields | 4.5:1 | Secondary text moves toward the field's readable text color | The same grey page would otherwise put near-black hints on a dark field |

Use 4.5:1 as the target for [ordinary text](https://www.w3.org/WAI/WCAG22/Understanding/contrast-minimum.html)
and 3:1 for [meaningful graphical marks](https://www.w3.org/WAI/WCAG22/Understanding/non-text-contrast.html).
The switch knob and pressed-label thresholds above are internal checks.
Those checks alone cannot establish conformance. Verify actual system
backgrounds and every control state on iOS.

**Shared styles** (`ThemeChrome.swift`), used before any local fix:

- `workoutChrome` on the app root: tint and default text are the theme's
  text color, and switches use the accent. Every earlier local tint in the
  app already used the text color. The window's tint carries the same
  choice to alerts, confirmation dialogs and menus.
- `ThemedForm`, `ThemedList` and `ThemedSection`: the theme's page, card
  rows, separators and section headings in place of the system's greys.
  The system's heading grey measures about 3.1:1 on Wheat.
- `.themeDim`, `.themeBad`, `.themeInk` and the other styles replace
  `.secondary`, `.red`, `.primary`, `.accentColor` and `.white`.
- `WorkoutButtonStyle` replaces the system's prominent buttons, which
  draw a white label on the tint, and destructive rows drawn in system red.
- Bars and banners use the theme's page and raised colors in place of
  system materials.

**Meaning never rests on color alone** where a custom accent can collide:

- Weekly chart: the chosen week has a text-colored marker under its bar,
  for older weeks and weeks with no training too. With
  `#000000 #ffffff #b3b3b3` the accent equals secondary text, and the
  chosen bar used to look like every other bar. The date and value
  announcement is unchanged.
- Sync status: each state has its own symbol beside its word. With
  `#121323 #e7e1d7 #f87171` the accent equals the error red.
- Timer phases: a work phase has a heavier accent border and its name. The
  earlier accent wash lowered the contrast of the text on it.
- Undo in the two banners is semibold and underlined.

**The demo figure follows the chosen theme.** Its muscle atlas paints with
the theme's raised, accent, line, panel and faint colors, as
`exerciseTexture.ts` does on the web. It used to pick Midnight or Paper
from the appearance alone. The atlas is repainted only when one of those
five colors changes, which includes a change between two dark themes. The
old atlas stays on screen until the new one is ready and playback is not
reset. Geometry, equipment, lighting and the floor are unchanged.

**Controls the system draws on its own grey** keep a readable text color
and caret. A mid-tone page with black text (`#777777 #000000 #ffffff`)
counts as dark, so its rounded text fields and keyboard bar are the
system's dark grey, where the theme's black text and caret would vanish.
The five rounded fields (sign-in email and code, emoji, start weight,
template weight) and the keyboard's Done buttons use the alert tint
there: the theme's text color when it reads on the system's grey, and
black or white when it does not. The email and emoji prompts use
`systemPrompt` so they can stay muted where there is enough contrast.
The fields retain native editing and caret behavior.

**The custom editor's preview** now paints valid colors exactly as screens
do. It used to raise its own text contrast while screens did not. Its note
reads "Some shades are adjusted on screen so text stays readable." when
the presentation step moved anything.

## Coverage by screen

T: app components that read theme tokens. C: system control themed through
the shared chrome. OS: drawn by iOS on its own surfaces, following the
theme's light or dark appearance and the window tint. D: data graphic.
S: intentional swatch.

| Area | Screens and states | How the theme reaches it |
| --- | --- | --- |
| Launch | Cached theme before the database opens, loading, unavailable, recovery | T page color. C text. OS spinner |
| Header and tabs | Brand row, tab bar, backups button | T. The brand mark uses the accent |
| Workout home | Empty home with New Workout and New Program, lineup, By program and combined lists, day sections, week picker | T cards. C list rows and headings. Row actions are text-colored (see open issues) |
| Program creation | Draft, templates, template detail, start weights, results | C forms and lists. OS segmented pickers and rounded text fields |
| Program editing | Edit program, Edit day, drag reordering and its buttons, tags, notes | T, as before. C section headings |
| Editor sheet | One-off workout, exercises, day, plates and gym floor | C form, switches, chips. OS stepper glyphs |
| Active workout | Slim header, timer, goal range, set entry, warm-up, swaps, supersets, drop sets, skip, finish, discard | T. C rows for the states the system list draws |
| Rest and timers | Rest row, timers list and back navigation, timer form, block editor, interval entry, runner | T and C. Runner buttons use the app's styles |
| Corrections | Set correction, duration, workout times, delete workout | T and C. OS date picker popover, tinted with the calendar role |
| Progress | Weekly chart, muscle map, exercise trend, body trend, history list and sheet, body journal and editor | D with theme tokens. C body editor form |
| Calendar | Month grid, marks, workout rows | T. S and D calendar marks |
| Guide and demo | Exercise guide, demo player | T. D demo figure painted with five theme tokens |
| Account | Profile, emoji, preferences, sync card, sign-in gate and sheet | T. OS rounded text fields with a readable text color |
| Themes | Chooser, System, custom editor, preview, alerts | T. S swatches. OS color picker |
| Files | Backups, goal review, program files, import and export | T cards in the goal review. C forms. OS file dialogs and share sheet |
| Trainer and client | Spaces, clients, check-ins, sharing, notes, assign program, Debug host | T cards. C forms and switches |
| Banners and alerts | Recovery, skip receipt, record notice, save failure, destructive confirmations | T banners. OS alerts with the window tint |

Sheets and covers inherit the root environment. Themed forms apply the
chrome again and set the sheet's page color, so a form does not depend on
where it is shown. The Debug pinned harnesses (`NAVIGATION_MODE`,
`CONTROLS_MODE`, `GUIDE_MODE`) still bypass the stored theme, and they now
get the same chrome with Midnight or Paper.

## Earlier design feedback

These were checked in the source before any edit and left as they were:
the slim active header with the timer, goal range, pause and overflow near
the title; the long exercise name across the width with the set type
below; the focused set card and its aligned actions; the themed swap
sheet; the empty Workout home with New Workout and New Program; settings
in Account; Timers back navigation; drag reordering in HIIT and Edit day
with their move buttons; the Progress chart and muscle map without
redundant titles; the compact footer; one-column layouts at large text.
No selector, accessibility identifier, accessibility label, auth gate or
validation rule changed. Sign-in stays closed.

## Where three colors fall short

**Addressed in this pass.** System defaults had leaked into buttons,
secondary text, errors, forms, lists, bars, plates and chips. Those
controls now use shared styles. The table above covers the contrast
adjustments made at display time. Neither change needs extra color pickers.

**Proposed next steps, ranked by priority.** These are recommendations.
No new settings have been saved.

1. **Status colors for custom themes. High.** The error and warning colors
   come from two fixed sets. "Start from a theme" on Espresso, Walnut,
   Cocoa or Wheat loses the red those themes tuned by hand. On some
   mid-tone pages the fallback error text matches ordinary text. Offer
   two optional advanced colors, Error and Warning. Check them at 4.5:1
   for normal text and 3:1 for marks. Retain words and symbols for status.
2. **Dark or light controls on mid-tone pages. Medium.** A page is dark
   unless its luminance is above 0.4. `#777777` and `#a8a8a8` pages with
   black text get the dark keyboard, sheets and alerts. Test an optional
   Light or Dark override for native controls. Keep Automatic as the
   default for existing themes.
3. **An action color. Medium.** The accent means "goal met", so controls
   use the text color. Plain text actions in system rows then look like
   labels. Give row actions a button shape. This needs no stored change.
4. **Accent collisions. Medium.** The accent may equal secondary text or
   the error red. The weekly chart and sync status now carry shapes.
   Calendar marks, muscle shading and trend lines still rely on the accent.
   Show a nonblocking note in the editor when the accent is within
   1.5:1 of secondary text or the error color. The editor can calculate
   this locally.
5. **Card edges. Low.** Borders measure about 1.2:1 to 1.9:1 against the page, and
   flat cards at the contrast floor rely on them. Try the secondary text
   color for borders under Increase Contrast.
6. **System-drawn parts with no theme hook. Low.** Segmented controls,
   rounded text field fills, stepper glyphs, navigation titles,
   placeholders and the keyboard. Replace the first three with app
   components, or accept them.

**Compatibility for 1 and 2.** Before storing optional fields, check that
older web and phone clients can read, edit and back up an extended theme
without dropping those choices. Verify that a three-color backup still
produces the same colors. Add extended examples to the shared tests and
compare how web and iOS present them. Items 3 through 6 can be improved
without changing the stored format.

## Open issues

- Native build and simulator verification are pending.
- Plain text actions in system rows are text-colored (decision 3). The
  active workout's row actions were given button shapes. Lineup, draft,
  files and template rows were not.
- iOS owns the rounded text field fills, segmented controls, stepper
  glyphs, compact date button and calendar, navigation titles, keyboard,
  default placeholders, dialogs, menus and navigation bar blur. Check a
  mid-tone page with dark text after scrolling. The bar can darken behind
  the title and default placeholders can appear faint. Email and emoji
  have explicit prompts.
- The demo figure's floor and lighting follow the appearance only, as
  before.
- The muscle map's two lighter bands and the calendar marks can fall under
  3:1 on some themes. Their rows and labels carry the same information.
- `faint` is under 4.5:1 on the page in many built-in themes. Only the demo
  figure uses it, for outlines.
- Disabled buttons at 40% opacity, Increase Contrast and Reduce
  Transparency have no theme response yet.
- Whether row backgrounds, section headings and switch tints apply as
  intended inside every system form can only be seen on a device. The UI
  probe reports the colors available to sheets. It cannot read rendered pixels.

## Checks

Desktop, no Swift build. The replay repeats the presentation math on the
web's own tokens for all 26 built-in themes, their custom copies, twelve
boundary palettes and 20,000 sampled accepted palettes, and keeps the
answers embedded in `ThemePresentationTests.swift`.

~~~sh
pnpm exec vitest run --dir ios ios/scripts/theme-presentation.test.ts ios/scripts/themes.test.ts
python3 -B ios/VisualTests/test_exports.py
~~~

Only after reviewing an intentional change to the math or web tokens,
use `THEME_STAGE=write pnpm exec vitest run --dir ios ios/scripts/theme-presentation.test.ts`
to refresh the embedded test data. Rerun the checks without that flag.

On a Mac with `SIMULATOR_UDID` set, first the focused set, then every suite,
because shared styles reach every screen:

~~~sh
ios/scripts/verify.sh --filter 'ThemePresentationTests|ThemePaletteTests|testThemeSettings' \
    -only-testing:WorkoutGuyUITests/ThemeAdherenceTests \
    -only-testing:WorkoutGuyUITests/ThemeJourneyTests
ios/scripts/verify.sh
~~~

The demo export (`ios/DemoTests`, see [demo-player.md](demo-player.md))
now also checks the atlas with Plum, a dark preset with a pink accent:
`DemoTests/testAtlas` expects "Palette matches" beside "Atlas matches".

`ThemeAdherenceTests` launches with `-themeProbe`, a Debug-only hidden
element that reports the painted colors as hex. It covers a pick while the
sheet is open, the app behind the sheet, a second sheet, relaunch, reset,
System, a light preset with strengthened accent text, four boundary
palettes and large text.

Visual captures on the pinned iPhone 14 simulator (390×844 points, Xcode
27.3, iOS 27.3): seven themes (Midnight, System, Wheat and four boundary
palettes), five screens (home, Progress, Account, the theme sheet, Backups)
and default and accessibility text sizes, once under a light and once
under a dark simulator. A third pass repeats the light set with unfiltered
accessibility audits. The script fails if a chosen theme follows the
phone's appearance or if System does not.

~~~sh
bash ios/VisualTests/polish.sh
~~~

There are no approved references for these 140 captures. A person reviews
the first set.

## Expected visual changes

The existing reference images were not touched. These captures are
expected to differ and need the owner's review, not an update by an agent:

- Any screen with a system form or list: page, rows, separators and
  headings move from system greys to the theme. Under the pinned
  harnesses that means Midnight or Paper.
- System-tinted controls move from blue to the text color: toolbar
  buttons, pickers, text cursors, row actions, the brand mark (accent).
- Default text moves from pure white or black to the theme's text color
  (`#fafafa` on Midnight, `#18181b` on Paper).
- Prominent buttons (Finish workout, Create program, template and backup
  actions, timer controls) and destructive rows use the app's button
  shapes and are full width in bottom bars.
- The timer phase card, plate chips and plates, sync status symbol, weekly
  chart marker, Undo banners and bottom bars, as described above.
- The custom editor's preview and note for adjusted colors.
- The demo figure under any theme other than Midnight and Paper.
