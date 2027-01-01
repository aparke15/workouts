# workouts

- Implement and test every new feature and bug fix in both the web and iPhone apps. If a change applies to only one platform, explain why the other is unaffected.
- Package manager is **pnpm** (`pnpm install`, `pnpm test`, `pnpm exec …`, `pnpm dlx …`); never npm, npx or yarn, and never commit a `package-lock.json`.
- Node version comes from `.nvmrc`; run `nvm use` first.
- `local-assets/` holds personal data (gitignored). Never commit it; tests use synthetic fixtures only.

## Compute

Several agents share the desktop, one Mac (Gaius) and the five Macs that GitHub runs at once.

- While working, run only the tests your change can affect (`pnpm test src/sync`, `pnpm e2e e2e/sync.spec.ts`). Run a whole suite once, on the final commit.
- When reviewing, read the CI result for that commit instead of running the same suites again. Run what CI doesn't cover, or what you need to prove a finding.
- Leave the 3D demo sweep (`@3d` in `e2e/howto.spec.ts`) to CI unless you changed a demo, the viewer or the figure. It takes over an hour of CPU time.
- A timeout during a full run usually means the machine is busy. Rerun that file alone before changing the test or its timeout.
- Push when the work is ready, not after every commit: each push to a pull request restarts all of CI.
- Run iPhone tests on GitHub, not on Gaius: a few tests while working, everything on one iOS version once, before the merge. The commands are in `ios/docs/verification.md`. Skip them when nothing under `ios/` or `fixtures/` changed.
- Use Gaius only for what GitHub's Macs can't do: quick rebuilds while editing Swift, the visual tests, and iOS 26.3 or 27.3.

## Agent skills

### Issue tracker

Issues are tracked in GitHub Issues on `aparke15/workouts`, via the `gh` CLI. See `docs/agents/issue-tracker.md`.

### Triage labels

The five default labels: `needs-triage`, `needs-info`, `ready-for-agent`, `ready-for-human`, `wontfix`. See `docs/agents/triage-labels.md`.

### Domain docs

Single-context: one `GLOSSARY.md` and `docs/adr/` at the repo root. See `docs/agents/domain.md`.
