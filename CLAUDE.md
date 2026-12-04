# workouts

- Package manager is **pnpm** (`pnpm install`, `pnpm test`, `pnpm exec …`, `pnpm dlx …`); never npm, npx or yarn, and never commit a `package-lock.json`.
- Node version comes from `.nvmrc`; run `nvm use` first.
- `local-assets/` holds personal data (gitignored). Never commit it; tests use synthetic fixtures only.

## Agent skills

### Issue tracker

Issues are tracked in GitHub Issues on `aparke15/workouts`, via the `gh` CLI. See `docs/agents/issue-tracker.md`.

### Triage labels

The five default labels: `needs-triage`, `needs-info`, `ready-for-agent`, `ready-for-human`, `wontfix`. See `docs/agents/triage-labels.md`.

### Domain docs

Single-context: one `GLOSSARY.md` and `docs/adr/` at the repo root. See `docs/agents/domain.md`.
