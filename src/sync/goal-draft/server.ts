// In-process test transport only. Never imported by the site or a migration.
import type { TestServer } from '../testRemote';
import { asUser } from '../testServer';
import { rehearsalSQL } from './install';
import { goalRemote, type GoalRemote } from './protocol';

export type { GoalRemote } from './protocol';

export async function activate(server: TestServer, clients: { web: number; iphone: number }) {
  await server.pg.exec(rehearsalSQL(clients));
}

export function updatedClient(server: TestServer, account: string, space: string, protocol?: number): GoalRemote {
  return goalRemote(account, space, (name, args) => asUser(server.pg, account, async tx => {
    switch (name) {
      case 'goal_protocol':
        return (await tx.query<{ contract: unknown }>('select public.goal_protocol() as contract')).rows[0]!.contract;
      case 'goal_context':
        return (await tx.query<{ context: unknown }>('select public.goal_context($1, $2, $3) as context',
          [space, args.p_id, args.p_version])).rows[0]!.context;
      case 'pull_goal_records':
        return (await tx.query('select * from public.pull_goal_records($1, $2, $3, $4, $5)',
          [space, args.p_version, args.p_after, args.p_limit, args.p_kinds])).rows;
      case 'push_records':
        return (await tx.query('select * from public.push_records($1, $2::jsonb, $3, $4::jsonb)',
          [space, JSON.stringify(args.p_rows), args.p_version, args.p_review ? JSON.stringify(args.p_review) : null])).rows;
    }
  }), () => {}, protocol);
}
