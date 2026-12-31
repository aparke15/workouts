/*
 * demo-data.ts as the saved state of the iPhone app's stand-in server
 * (SyntheticAccountServer.State in ios/WorkoutKit/Sources/WorkoutSync/SyntheticAccount.swift).
 * The app opens it like any account, so the screenshots need no code of their own in the app.
 */
import type { Demo, PersonKey } from './demo-data';

/** Sign in as <login>@example.invalid. Only the trainer's address is ever shown, and example.com is reserved. */
export const LOGINS: Record<PersonKey, string> = { trainer: 'avery', client: 'sam', riley: 'riley', jordan: 'jordan' };
const TRAINER_EMAIL = 'avery@example.com';

export function syntheticState(demo: Demo, now: number) {
  let revision = 0;
  const account = (p: PersonKey) => `synthetic-${LOGINS[p]}`;
  const people = Object.keys(demo.people) as PersonKey[];
  const row = (r: { kind: string; data: { id: string } }, where: { set: string; owner: string; space?: string }) => ({ ...where, kind: r.kind, id: r.data.id, rev: ++revision, data: JSON.stringify(r.data) });
  const clients = demo.spaces.filter((s) => !s.personal);
  const rows = [
    ...demo.spaces.flatMap((s) => s.rows.map((r) => row(r, { set: 'space', owner: '', space: `space-${s.key}` }))),
    ...people.flatMap((p) => demo.people[p].rows.map((r) => row(r, { set: 'account', owner: account(p) }))),
  ];
  const memberships = Object.fromEntries(
    people.map((p) => [
      account(p),
      demo.spaces.flatMap((s) => {
        if (s.personal) return s.person === p ? [{ id: `space-${s.key}`, role: 'personal' }] : [];
        if (p === 'trainer') return [{ id: `space-${s.key}`, role: 'trainer' }];
        return s.person === p ? [{ id: `space-${s.key}`, role: 'client' }] : [];
      }),
    ]),
  );
  return {
    online: true,
    revision,
    refresh: {},
    access: {},
    memberships,
    accountTypes: Object.fromEntries(people.map((p) => [account(p), demo.people[p].type])),
    rows,
    seeded: people.map(account),
    places: Object.fromEntries(
      clients.map((s) => [`space-${s.key}`, { name: s.name!, trainer: TRAINER_EMAIL, members: s.person ? 2 : 1, code: `${s.key}0invite0000000`.slice(0, 16), expires: now + 13 * 86_400_000 }]),
    ),
    shares: clients.flatMap((s) => {
      const shares = s.person && demo.people[s.person].shares;
      if (!shares) return [];
      const share = (what: string) => `${what}|${account(s.person!)}|space-${s.key}`;
      return [...(shares.weight ? [share('weight')] : []), ...(shares.checkIns ? [share('check_ins')] : [])];
    }),
    serial: 0,
    wrongCodes: {},
    events: [],
  };
}
