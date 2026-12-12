# exercise how-tos: style guide

How-tos answer "how do I do this one?" in a few seconds on a phone screen.

## shape and limits

Every built-in how-to in `src/data/howtos/howtos.json` has four plain-text lists:

- `setup`: 1–3 lines — where you stand or sit, grip, and how the station is set up
- `steps`: 2–5 lines — the movement, one line per phase
- `cues`: 2–4 lines — short, imperative reminders ("drive through the whole foot")
- `mistakes`: 1–3 lines — what goes wrong and how to fix it ("knees caving in: push them out over the toes")

Muscles come from the library entry (`LibraryEntry.muscles`), so do not repeat them in the how-to text.

Hard limits (enforced by `parseHowTo` and tests):
- Each line: 1–120 characters, trimmed, no control characters (no newlines or tabs).
- Whole how-to: ≤ 1,200 characters total across all lines.
- Plain text only: no markdown, no links (`http://`, `https://`, `www.`).

## tone and content rules

- **Second person, lowercase** (matching the rest of the app).
- Use the same words as `GLOSSARY.md` (set, rep, goal).
- **No prescriptions**: never write rep schemes, set counts, or weights (no "3×10", no "start with 20 lb").
- **No medical claims**: never say an exercise is "safe for bad knees" or "fixes back pain".
- **No brand names**: say "cable station" or "stair climber", not brand names.
- **Own words, no pasting**: never copy text from third-party datasets, websites, or `local-assets/`. If you are unsure of an exercise, verify its mechanics from public-domain sources (such as `free-exercise-db`) or coaching references, then write the how-to fresh in our voice.

## authoring workflow

1. Run `pnpm howto-status` to see which catalog exercises still need a how-to, grouped by tier (curated, in templates, rest), and to catch any stale keys.
2. Add or update entries in `src/data/howtos/howtos.json` (one entry per line, keys sorted alphabetically by `libraryKey(entry.name)`).
3. Run `pnpm test` to validate keys, schema, limits, and duplicate-line checks.
4. **PR checklist**: each new or edited how-to was read by a person before merge.
