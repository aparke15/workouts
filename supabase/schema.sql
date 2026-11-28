-- lift log: cloud sync schema. Run once in the Supabase SQL editor (safe to re-run).
--
-- A "space" is a set of programs shared by its members (you and her). Every synced record
-- (program, day, exercise, set plan, set log) is one row in `records`, holding the record as
-- JSON. Conflicts are last-write-wins per record on the client's `updatedAt`.
--
-- Clients only read `records` directly. All writes go through `push_records`, which:
--   * checks membership,
--   * keeps a row only if it is newer than what's stored (ties broken by content, so every
--     device settles on the same winner),
--   * stamps each accepted row with a server revision `rev`. Pushes to one space are
--     serialized, so revisions become visible in order and "everything with rev > n" never
--     skips a row. Clients pull by rev, not by their own clocks.

create table if not exists public.spaces (
  id uuid primary key default gen_random_uuid(),
  name text not null default 'lift log',
  invite_code text not null unique default substr(replace(gen_random_uuid()::text, '-', ''), 1, 8),
  created_by uuid references auth.users (id) on delete set null,
  created_at timestamptz not null default now()
);

create table if not exists public.space_members (
  space_id uuid not null references public.spaces (id) on delete cascade,
  user_id uuid not null references auth.users (id) on delete cascade,
  joined_at timestamptz not null default now(),
  primary key (space_id, user_id)
);

create sequence if not exists public.records_rev;

create table if not exists public.records (
  space_id uuid not null references public.spaces (id) on delete cascade,
  kind text not null check (kind in ('programs', 'days', 'exercises', 'setPlans', 'setLogs')),
  id text not null,
  data jsonb not null,
  -- The record's updatedAt (epoch ms, client clock): the last-write-wins key.
  updated_at bigint not null,
  -- Server revision, assigned on every accepted write: the pull cursor.
  rev bigint not null,
  pushed_by uuid,
  primary key (space_id, kind, id)
);

create index if not exists records_space_rev on public.records (space_id, rev);

-- ---------- access ----------

create or replace function public.is_space_member(p_space uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.space_members m where m.space_id = p_space and m.user_id = auth.uid()
  );
$$;

alter table public.spaces enable row level security;
alter table public.space_members enable row level security;
alter table public.records enable row level security;

drop policy if exists "members read their spaces" on public.spaces;
create policy "members read their spaces" on public.spaces
  for select to authenticated using (public.is_space_member(id));

drop policy if exists "members read members" on public.space_members;
create policy "members read members" on public.space_members
  for select to authenticated using (public.is_space_member(space_id));

drop policy if exists "members read records" on public.records;
create policy "members read records" on public.records
  for select to authenticated using (public.is_space_member(space_id));

-- No insert/update/delete policies: writes only happen through the functions below.
revoke insert, update, delete, truncate on public.spaces, public.space_members, public.records from anon, authenticated;

-- ---------- functions ----------

create or replace function public.create_space(p_name text default 'lift log')
returns public.spaces
language plpgsql
security definer
set search_path = ''
as $$
declare
  s public.spaces;
begin
  if auth.uid() is null then
    raise exception 'sign in first' using errcode = '28000';
  end if;
  insert into public.spaces (name, created_by) values (coalesce(nullif(trim(p_name), ''), 'lift log'), auth.uid())
  returning * into s;
  insert into public.space_members (space_id, user_id) values (s.id, auth.uid());
  return s;
end;
$$;

create or replace function public.join_space(p_code text)
returns public.spaces
language plpgsql
security definer
set search_path = ''
as $$
declare
  s public.spaces;
begin
  if auth.uid() is null then
    raise exception 'sign in first' using errcode = '28000';
  end if;
  select * into s from public.spaces where invite_code = lower(trim(p_code));
  if not found then
    raise exception 'no space with that code' using errcode = 'P0002';
  end if;
  insert into public.space_members (space_id, user_id) values (s.id, auth.uid())
  on conflict do nothing;
  return s;
end;
$$;

-- p_rows: [{ "kind": "...", "id": "...", "data": {...}, "updated_at": 123 }, ...]
-- Returns the stored version of every pushed record that lost (an older or tied write),
-- so the pushing device can take the winner instead of keeping its own copy.
drop function if exists public.push_records(uuid, jsonb);
create function public.push_records(p_space uuid, p_rows jsonb)
returns table (kind text, id text, data jsonb, updated_at bigint, rev bigint)
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not public.is_space_member(p_space) then
    raise exception 'not a member of this space' using errcode = '42501';
  end if;
  -- One push per space at a time, so revisions commit in order.
  perform pg_advisory_xact_lock(hashtextextended(p_space::text, 0));

  create temp table if not exists pg_temp.incoming (kind text, id text, data jsonb, updated_at bigint) on commit drop;
  truncate pg_temp.incoming;
  insert into pg_temp.incoming
    select distinct on (r.kind, r.id) r.kind, r.id, r.data, r.updated_at
    from jsonb_to_recordset(p_rows) as r (kind text, id text, data jsonb, updated_at bigint)
    order by r.kind, r.id, r.updated_at desc;

  insert into public.records as cur (space_id, kind, id, data, updated_at, rev, pushed_by)
    select p_space, i.kind, i.id, i.data, i.updated_at, nextval('public.records_rev'), auth.uid()
    from pg_temp.incoming i
  on conflict (space_id, kind, id) do update
    set data = excluded.data, updated_at = excluded.updated_at, rev = excluded.rev, pushed_by = excluded.pushed_by
    where (cur.updated_at, md5(cur.data::text)) < (excluded.updated_at, md5(excluded.data::text));

  return query
    select r.kind, r.id, r.data, r.updated_at, r.rev
    from pg_temp.incoming i
    join public.records r on r.space_id = p_space and r.kind = i.kind and r.id = i.id
    where r.updated_at <> i.updated_at or r.data <> i.data;
end;
$$;

revoke execute on function public.is_space_member(uuid) from public, anon;
revoke execute on function public.create_space(text) from public, anon;
revoke execute on function public.join_space(text) from public, anon;
revoke execute on function public.push_records(uuid, jsonb) from public, anon;
grant execute on function public.is_space_member(uuid) to authenticated;
grant execute on function public.create_space(text) to authenticated;
grant execute on function public.join_space(text) to authenticated;
grant execute on function public.push_records(uuid, jsonb) to authenticated;
grant select on public.spaces, public.space_members, public.records to authenticated;
