# workouts

- Package manager is **pnpm** (`pnpm install`, `pnpm test`, `pnpm exec …`, `pnpm dlx …`); never npm, npx or yarn, and never commit a `package-lock.json`.
- Node version comes from `.nvmrc`; run `nvm use` first.
- `local-assets/` holds personal data (gitignored). Never commit it; tests use synthetic fixtures only.
