# Themes and the theme editor · #123

## Try it offline

1. Open **Account** and tap **Theme**. The sheet opens on the current
   theme and on the dark or light list that holds it.
2. Tap any of the 26 built-in themes, or **System**. A pick saves at once
   and the app behind the sheet changes. The sheet stays open to try
   another. **System** shows Midnight or Paper by the iPhone's appearance.
3. **Make your own theme** opens the editor. Pick a background, text and
   accent with the color picker or type a hex code. **Start from a theme**
   copies a built-in theme's three colors. The preview shows a card,
   secondary text, a button and a goal hit worked out from the colors.
4. The readability line gives both contrast ratios. Text needs 4.5:1 on
   the background and the accent 3:1. **Use this theme** stays off until
   both pass. **Reset colors** returns to the colors you opened with.
5. **Use the default theme** returns to Midnight. Your own colors stay
   saved and **Custom** stays in the list.

## Behavior and limits

- The theme lives in the account settings row (`theme`, `customTheme`),
  as on the web. Other settings in the row stay. A missing or deleted row,
  an unknown name or `custom` without colors reads as Midnight, the default.
  Custom colors are kept when another theme is picked.
- **Launch screen.** iOS draws it before the app runs, so it can't follow a
  chosen theme. `LaunchBackground` in the asset catalog is Midnight's page
  color, the same on a light phone. Change both together.
- Every built-in token comes from `src/index.css`. Custom themes derive
  the other 14 tokens with the web's `customTokens` math, including the
  readable secondary text step and black or white text on the accent.
- The store rechecks the reviewed theme fields, the space and the
  connection. A theme change by restore or another writer shows **Theme
  changed** and the latest theme. Changes to other settings do not
  conflict. Unreadable colors, unknown names and `custom` without saved
  colors are refused in the store as well as in the editor. Repeating the
  current choice writes nothing.
- A failed write rolls back and offers **Retry**. The app keeps showing the
  previous theme.
- An incomplete hex code disables **Use this theme** until it is valid or
  the field loses focus and restores the last valid color. If a backup
  includes unreadable colors, the app uses Midnight and keeps the original
  colors available for editing. This also protects the launch preview.
- The theme, unit, calendar mark, workout view, countdown and plates share one settings row.
  Changing one preserves the others and advances its version beyond any
  restored timestamp. A write that would move the row beyond the backup
  time or size limit leaves the previous version intact.
- The web has no separate theme file. Themes travel with account records
  in a phone backup, so restoring with account records brings the theme,
  and skipping them keeps the current one.
- The app paints a theme before the database opens from
  `theme-cache.json` beside the database. The database stays the source of
  truth and replaces the cache after it opens.
- Themed components follow every token. System forms, lists, switches and
  tinted controls follow the theme through the shared chrome
  ([ui-polish.md](ui-polish.md)). Alerts, menus and the keyboard follow the
  theme's light or dark appearance, and alerts and menus take a readable
  tint. Midnight and Paper keep their exact existing values.
- The phone paints a custom theme with `ThemePresentation`: the web's
  tokens, with the pairs the web never checks made readable (text on
  cards, secondary text on every surface, the accent and status colors on
  cards, the pressed primary button). The saved three colors, the resolved
  tokens and every built-in theme are unchanged. The editor's preview
  shows the painted result and says when a shade was adjusted.
- Pinned visual harnesses (`NAVIGATION_MODE`, `CONTROLS_MODE`,
  `GUIDE_MODE`) force an appearance from outside the app. In those Debug
  runs the stored theme yields and Midnight or Paper is painted. System
  controls in those captures now use the theme, so the approved
  references need the owner's review ([ui-polish.md](ui-polish.md)).

## Accessibility

Each theme is a button with its name, Dark or Light as its value and the
selected trait. At accessibility text sizes the list becomes one column
and the dark and light buttons stack. Swatches scale with text and are
hidden from VoiceOver. Every control is at least 44 points tall. A pick
and a change in readability are announced.

## Focused checks

Use synthetic data. The web replay needs no Swift build. It checks the
Swift table against `src/index.css`, the native name list against
`THEME_NAMES`, the existing Midnight and Paper values, and the web answers
embedded in `ThemePaletteTests.swift` (26 starting points and six edge
cases, plus settings rows read by `getAccountSettings`).

~~~sh
pnpm exec vitest run --dir ios ios/scripts/themes.test.ts ios/scripts/theme-presentation.test.ts
# After a web theme change, refresh the embedded answers:
THEME_STAGE=write pnpm exec vitest run --dir ios ios/scripts/themes.test.ts
THEME_STAGE=write pnpm exec vitest run --dir ios ios/scripts/theme-presentation.test.ts
~~~

`theme-presentation.test.ts` replays how the phone paints a theme and
keeps its answers in `ThemePresentationTests.swift`.

On a Mac with `SIMULATOR_UDID` set:

~~~sh
ios/scripts/verify.sh --filter 'ThemePaletteTests|testThemeSettings' \
    -only-testing:WorkoutGuyUITests/ThemeJourneyTests
~~~

`ThemeJourneyTests` covers built-in, system and custom themes, unreadable
colors, hex entry, reset, Retry and Cancel after a failed write
(`-failFirstTheme`), a conflicting change (`-staleFirstTheme`), large text
and offline relaunch.

## Visual checks

The disposable export seeds the settings row from `THEME_FIXTURE` and
forces no appearance. Six states at default and accessibility text sizes:
the list on Midnight, Paper's light list, System under the pinned light
appearance, the editor on a custom theme, the editor with unreadable
colors, and the Account tab painted by the custom theme.

~~~sh
bash ios/VisualTests/theme.sh
# Set out to the results directory printed by the script.
THEME_WEB_DIR="$out/web" pnpm exec playwright test -c ios/VisualTests/theme.config.ts
python3 -B ios/VisualTests/theme.py gallery "$out/first-png" --web "$out/web" --out "$out/themes.html"
~~~

Capture twice on the pinned iPhone 14 simulator with Xcode 27.3 and iOS
27.3. The second pass also runs unfiltered accessibility audits. There
are twelve theme states in the [combined gallery](offline-training.md).
Keep proposed images separate from the references until the owner approves them.
