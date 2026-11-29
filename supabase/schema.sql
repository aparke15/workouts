-- workout guy: cloud sync schema. Run once in the Supabase SQL editor (safe to re-run).
--
-- Every account picks a type once: 'trainer' or 'individual'. A "space" is a set of programs
-- shared by its members. Everyone gets a personal space that nobody can join. Trainer accounts
-- can also make a space per client (one client per invite code); any account can join a
-- trainer's space as its client. Clients log sets and workouts (adding sets or exercises as they go)
-- but can't change the program itself. Every synced record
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
  name text not null default 'workout guy',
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

-- Added for trainer/client roles (alter, so re-running upgrades an existing project).
alter table public.spaces add column if not exists personal boolean not null default false;
alter table public.spaces add column if not exists trainer_email text;
alter table public.space_members add column if not exists role text not null default 'client';
do $$ begin
  alter table public.space_members add constraint space_members_role check (role in ('trainer', 'client'));
exception when duplicate_object then null;
end $$;
-- Spaces made before roles existed: the creator is the trainer.
update public.space_members m set role = 'trainer'
  from public.spaces s where s.id = m.space_id and s.created_by = m.user_id and m.role <> 'trainer';

create sequence if not exists public.records_rev;

create table if not exists public.records (
  space_id uuid not null references public.spaces (id) on delete cascade,
  kind text not null,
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

-- Record kinds (re-created so new kinds reach existing projects).
alter table public.records drop constraint if exists records_kind_check;
alter table public.records add constraint records_kind_check
  check (kind in ('programs', 'days', 'exercises', 'setPlans', 'setLogs', 'workouts'));

-- Account type, chosen once after the first sign-in.
create table if not exists public.profiles (
  user_id uuid primary key references auth.users (id) on delete cascade,
  account_type text not null check (account_type in ('trainer', 'individual')),
  created_at timestamptz not null default now()
);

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

create or replace function public.member_role(p_space uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select m.role from public.space_members m where m.space_id = p_space and m.user_id = auth.uid();
$$;

alter table public.profiles enable row level security;
alter table public.spaces enable row level security;
alter table public.space_members enable row level security;
alter table public.records enable row level security;

drop policy if exists "read own profile" on public.profiles;
create policy "read own profile" on public.profiles
  for select to authenticated using (user_id = auth.uid());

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
revoke insert, update, delete, truncate on public.profiles, public.spaces, public.space_members, public.records from anon, authenticated;

-- ---------- functions ----------

-- This account's type, or null until it's chosen.
create or replace function public.my_account_type()
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select p.account_type from public.profiles p where p.user_id = auth.uid();
$$;

-- Sets this account's type. It can only be chosen once; returns whatever is stored.
create or replace function public.set_account_type(p_type text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null then
    raise exception 'sign in first' using errcode = '28000';
  end if;
  if p_type not in ('trainer', 'individual') then
    raise exception 'unknown account type' using errcode = '22023';
  end if;
  insert into public.profiles (user_id, account_type) values (auth.uid(), p_type) on conflict (user_id) do nothing;
  return public.my_account_type();
end;
$$;

-- Every space this account belongs to, with its role there. Clients don't get the invite code.
drop function if exists public.my_spaces();
create function public.my_spaces()
returns table (id uuid, name text, invite_code text, personal boolean, trainer_email text, role text, members int)
language sql
stable
security definer
set search_path = ''
as $$
  select s.id, s.name, case when m.role = 'trainer' then s.invite_code end, s.personal, s.trainer_email, m.role,
    (select count(*)::int from public.space_members x where x.space_id = s.id)
  from public.space_members m
  join public.spaces s on s.id = m.space_id
  where m.user_id = auth.uid()
  order by s.personal desc, s.created_at;
$$;

-- Creates a space with the caller as trainer. A personal space is made at most once per account;
-- other spaces (one per client) need a trainer account.
drop function if exists public.create_space(text);
drop function if exists public.create_space(text, boolean);
create function public.create_space(p_name text default 'workout guy', p_personal boolean default false)
returns table (id uuid, name text, invite_code text, personal boolean, trainer_email text, role text, members int)
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_id uuid;
begin
  if auth.uid() is null then
    raise exception 'sign in first' using errcode = '28000';
  end if;
  if not p_personal and public.my_account_type() is distinct from 'trainer' then
    raise exception 'only trainer accounts can add clients' using errcode = '42501';
  end if;
  if p_personal then
    select s.id into v_id from public.spaces s where s.created_by = auth.uid() and s.personal limit 1;
  end if;
  if v_id is null then
    insert into public.spaces (name, created_by, personal, trainer_email)
    values (coalesce(nullif(trim(p_name), ''), 'workout guy'), auth.uid(), p_personal, (select u.email from auth.users u where u.id = auth.uid()))
    returning spaces.id into v_id;
    insert into public.space_members (space_id, user_id, role) values (v_id, auth.uid(), 'trainer');
  end if;
  return query select * from public.my_spaces() ms where ms.id = v_id;
end;
$$;

-- Joins a trainer's space as its client. Each invite code is for one client.
drop function if exists public.join_space(text);
create function public.join_space(p_code text)
returns table (id uuid, name text, invite_code text, personal boolean, trainer_email text, role text, members int)
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  s public.spaces;
begin
  if auth.uid() is null then
    raise exception 'sign in first' using errcode = '28000';
  end if;
  select * into s from public.spaces sp where sp.invite_code = lower(trim(p_code)) and not sp.personal;
  if not found then
    raise exception 'no trainer with that code' using errcode = 'P0002';
  end if;
  if not public.is_space_member(s.id) then
    if exists (select 1 from public.space_members m where m.space_id = s.id and m.role = 'client') then
      raise exception 'that invite code has already been used' using errcode = '42501';
    end if;
    insert into public.space_members (space_id, user_id, role) values (s.id, auth.uid(), 'client');
  end if;
  return query select * from public.my_spaces() ms where ms.id = s.id;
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
  -- Clients log sets and workouts; goals move with their logs (set plans), and they can add a set
  -- or an exercise mid-workout. Programs and their days are the trainer's.
  if public.member_role(p_space) = 'client'
     and exists (select 1 from jsonb_array_elements(p_rows) e where e->>'kind' not in ('setLogs', 'setPlans', 'workouts', 'exercises')) then
    raise exception 'only the trainer can change programs' using errcode = '42501';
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
revoke execute on function public.member_role(uuid) from public, anon;
revoke execute on function public.my_account_type() from public, anon;
revoke execute on function public.set_account_type(text) from public, anon;
revoke execute on function public.my_spaces() from public, anon;
revoke execute on function public.create_space(text, boolean) from public, anon;
revoke execute on function public.join_space(text) from public, anon;
revoke execute on function public.push_records(uuid, jsonb) from public, anon;
grant execute on function public.is_space_member(uuid) to authenticated;
grant execute on function public.member_role(uuid) to authenticated;
grant execute on function public.my_account_type() to authenticated;
grant execute on function public.set_account_type(text) to authenticated;
grant execute on function public.my_spaces() to authenticated;
grant execute on function public.create_space(text, boolean) to authenticated;
grant execute on function public.join_space(text) to authenticated;
grant execute on function public.push_records(uuid, jsonb) to authenticated;
grant select on public.profiles, public.spaces, public.space_members, public.records to authenticated;
