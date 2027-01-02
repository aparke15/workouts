/*
 * The journey map: every journey of the iPhone specs (docs/specs/iphone-workout.md W1–W4,
 * docs/specs/iphone-transfer-sync.md B1–B4, S1–S5) and every Playwright spec under e2e/, with the
 * parity cases that stand for it or the reason none does yet. The check (parity.test.ts) fails
 * when an e2e spec is added without a line here, or a case names a journey not listed.
 */

export interface Journey {
  id: string;
  /** Where it's defined: a spec section or an e2e file. */
  source: string;
  /** Why no fixture covers it (yet), and where it is covered instead. Only when no case names it. */
  deferred?: string;
}

const W = 'docs/specs/iphone-workout.md';
const T = 'docs/specs/iphone-transfer-sync.md';
const sync = 'needs a server and two clients; covered by src/sync/*.test.ts against the real schema in PGlite and by #120';
const ui = 'screen behaviour only (no rule in src/domain or src/db to freeze); #121 covers it with XCUITest';

export const JOURNEYS: Journey[] = [
  { id: 'W1', source: W },
  { id: 'W2', source: W },
  { id: 'W3', source: W },
  { id: 'W4', source: W },
  { id: 'B1', source: T },
  { id: 'B2', source: T },
  { id: 'B3', source: T },
  { id: 'B4', source: T },
  { id: 'S1', source: T },
  { id: 'S2', source: T },
  { id: 'S3', source: T, deferred: `first-load staging and resume: ${sync}` },
  { id: 'S4', source: T, deferred: `suspended network steps across space switches: ${sync}` },
  { id: 'S5', source: T, deferred: 'authentication and revocation: needs real test identities (#120, #122)' },
  { id: 'apple', source: 'e2e/apple.spec.ts', deferred: 'Sign in with Apple: authentication only. See AppleSignInTests and AccountSyncTests.' },
  { id: 'assign', source: 'e2e/assign.spec.ts', deferred: `trainer assignment: ${sync} (#122)` },
  { id: 'backup', source: 'e2e/backup.spec.ts' },
  { id: 'body-map', source: 'e2e/body-map.spec.ts', deferred: ui },
  { id: 'body', source: 'e2e/body.spec.ts' },
  { id: 'clients', source: 'e2e/clients.spec.ts', deferred: `client overview: ${sync} (#122)` },
  { id: 'delete-program', source: 'e2e/delete-program.spec.ts' },
  { id: 'edit-workout', source: 'e2e/edit-workout.spec.ts' },
  { id: 'google', source: 'e2e/google.spec.ts', deferred: 'Google sign-in: authentication only (#120)' },
  { id: 'gym-floor', source: 'e2e/gym-floor.spec.ts' },
  { id: 'history', source: 'e2e/history.spec.ts' },
  { id: 'howto', source: 'e2e/howto.spec.ts', deferred: `exercise how-tos and demos: ${ui}` },
  { id: 'iphone-verification', source: 'e2e/iphone-verification.spec.ts', deferred: 'Hosted email verification uses WebKit and a one-time challenge. See AccountSyncTests and the isolated sign-in checks in #120.' },
  { id: 'keep-both-copies', source: 'e2e/keep-both-copies.spec.ts', deferred: 'Blocked goal recovery needs two replicas and an interrupted first load. See src/sync/keep-both-copies.test.ts and the S3/S4 iPhone checks in #120.' },
  { id: 'large-text', source: 'e2e/large-text.spec.ts', deferred: `text at 200%: ${ui}` },
  { id: 'library', source: 'e2e/library.spec.ts', deferred: `exercise library search: ${ui}` },
  { id: 'library-reports', source: 'e2e/library-reports.spec.ts', deferred: `reporting and withdrawing a shared exercise: ${ui} (withdrawing is web only)` },
  { id: 'loading-space', source: 'e2e/loading-space.spec.ts', deferred: `first load: ${sync} (S3)` },
  { id: 'log-workout', source: 'e2e/log-workout.spec.ts' },
  { id: 'new-program', source: 'e2e/new-program.spec.ts' },
  { id: 'notes', source: 'e2e/notes.spec.ts' },
  { id: 'one-off', source: 'e2e/one-off.spec.ts' },
  { id: 'per-side', source: 'e2e/per-side.spec.ts' },
  { id: 'refused', source: 'e2e/refused.spec.ts' },
  { id: 'restore-program', source: 'e2e/restore-program.spec.ts' },
  { id: 'restore', source: 'e2e/restore.spec.ts' },
  { id: 'set-types', source: 'e2e/set-types.spec.ts' },
  { id: 'several-programs', source: 'e2e/several-programs.spec.ts' },
  { id: 'superset', source: 'e2e/superset.spec.ts' },
  { id: 'switch', source: 'e2e/switch.spec.ts' },
  { id: 'sync', source: 'e2e/sync.spec.ts', deferred: `live sync: ${sync}` },
  { id: 'skip-workout', source: 'e2e/skip-workout.spec.ts', deferred: 'Whole-day skip and reversal need new replay actions. Web workout tests cover the rules pending #121.' },
  { id: 'templates', source: 'e2e/templates.spec.ts', deferred: 'Catalog selection and one-off templates need new replay inputs. Web template tests cover the rules pending #121.' },
  { id: 'timers', source: 'e2e/timers.spec.ts' },
  { id: 'trainer', source: 'e2e/trainer.spec.ts', deferred: `trainer workflow: ${sync} (#122)` },
  { id: 'local/goal-review', source: 'e2e/local/goal-review.spec.ts', deferred: 'interactive conflict choices need the S4 restored-goals replay and native UI (#120)' },
  { id: 'local/new-week', source: 'e2e/local/new-week.spec.ts' },
  { id: 'local/nudge', source: 'e2e/local/nudge.spec.ts' },
  { id: 'local/update', source: 'e2e/local/update.spec.ts', deferred: 'service-worker update: replaced by an installed-app upgrade on iPhone (#123)' },
];
