// Node only. Both callers own a new disposable database. A release
// capability is an input from the installer, never from an app session.
import { readFileSync } from 'node:fs';

import { webProtocol } from './version.ts';

export function rehearsalSQL(clients: { web: number; iphone: number }) {
  if (clients.web !== webProtocol || clients.iphone !== webProtocol) throw new Error('wait for both clients');
  return [
    'create schema workout_draft;',
    'revoke all on schema workout_draft from public, anon, authenticated;',
    'create table workout_draft.releases (client text primary key, version integer not null);',
    'revoke all on workout_draft.releases from public, anon, authenticated;',
    `insert into workout_draft.releases values ('web', ${clients.web}), ('iphone', ${clients.iphone});`,
    readFileSync(new URL('./protocol.sql', import.meta.url), 'utf8'),
  ].join('\n');
}
