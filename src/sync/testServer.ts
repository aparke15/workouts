/*
 * The server for tests: supabase/schema.sql in PGlite, with a minimal stand-in for what
 * Supabase provides around it (the anon and authenticated roles, auth.users, auth.uid()).
 * Used by schema.test.ts, the in-process remote (testRemote.ts) and e2e/fake-supabase.ts.
 * See docs/adr/0001-sync-tests-run-the-real-schema.md.
 *
 * e2e/fake-supabase.ts runs with plain `node`, so this file imports nothing from the app.
 */
import { PGlite, type Transaction } from '@electric-sql/pglite';
import { readFileSync } from 'node:fs';

export const SUPABASE_STUB = `
  create role anon nologin;
  create role authenticated nologin;
  grant usage on schema public to anon, authenticated;
  create schema auth;
  grant usage on schema auth to anon, authenticated;
  create table auth.users (id uuid primary key, email text unique, encrypted_password text);
  create function auth.uid() returns uuid language sql stable as
    $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
`;

/**
 * How long a test hook may take to start the server. PGlite and the schema take about a second,
 * but much longer on a busy machine or a small CI runner than Vitest's default 10 s hook timeout.
 */
export const START_TIMEOUT_MS = 60_000;

export const schemaSql = (): string => readFileSync(new URL('../../supabase/schema.sql', import.meta.url), 'utf8');

/** A fresh database with the Supabase stand-in and the schema loaded. */
export async function startServer(): Promise<PGlite> {
  const pg = new PGlite();
  await pg.exec(SUPABASE_STUB);
  await pg.exec(schemaSql());
  return pg;
}

/**
 * Makes push_records work as it did before goals set by hand had a time (docs/adr/0012), the way
 * a database does until someone runs the new schema.sql: with no times, there's nothing to merge.
 */
export const forgetGoalTimes = (pg: PGlite) =>
  pg.exec(`create or replace function public.goal_time(p_plan jsonb) returns numeric language sql immutable set search_path = '' as 'select 0::numeric'`);

/**
 * Runs `fn` in one transaction as `user` (the authenticated role with their JWT subject), or as
 * anon without one: the way PostgREST runs a request.
 */
export function asUser<T>(pg: PGlite, user: string | undefined, fn: (tx: Transaction) => Promise<T>): Promise<T> {
  return pg.transaction(async (tx) => {
    await tx.query(`select set_config('request.jwt.claim.sub', $1, true)`, [user ?? '']);
    await tx.exec(`set local role ${user ? 'authenticated' : 'anon'}`);
    return fn(tx);
  });
}
