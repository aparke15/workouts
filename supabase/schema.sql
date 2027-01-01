-- workout guy: cloud sync schema. Run once in the Supabase SQL editor (safe to re-run).
--
-- Every account picks a type once: 'trainer' or 'individual'. A "space" is a set of programs
-- shared by its members. Everyone gets a personal space that nobody can join. Trainer accounts
-- can also make a space per client (one client per invite code); any account can join a
-- trainer's space as its client. Clients log sets and workouts (adding sets or exercises as they go)
-- but can't change the program itself. Every synced record
-- (program, day, exercise, set plan, set log) is one row in `records`, holding the record as
-- JSON. Conflicts are last-write-wins per record on the client's `updatedAt`, except that a set
-- plan's goal set by hand has a time of its own and is merged by it (docs/adr/0012).
--
-- Clients only read `records` directly. All writes go through `push_records`, which:
--   * checks membership and what the member's role may write,
--   * checks each record's shape, size and timestamp (nothing dated in the future),
--   * keeps a row only if it is newer than what's stored (ties broken by content, so every
--     device settles on the same winner),
--   * keeps the goal someone set last, whichever version of the set plan is newer,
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
-- One stay in a space. Someone who leaves and joins again gets a new one, so a request that names
-- it (depart_space) can never act on a later stay.
alter table public.space_members add column if not exists membership uuid not null default gen_random_uuid();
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
  check (kind in ('programs', 'days', 'exercises', 'setPlans', 'setLogs', 'exerciseNotes', 'noteReplies', 'workouts', 'programStates'));

-- Account type, chosen once after the first sign-in.
create table if not exists public.profiles (
  user_id uuid primary key references auth.users (id) on delete cascade,
  account_type text not null check (account_type in ('trainer', 'individual')),
  created_at timestamptz not null default now()
);

-- Added for hardening (alter, so re-running upgrades an existing project).
-- Who first wrote each record: a client may only fully edit exercises it added itself.
alter table public.records add column if not exists created_by uuid;
-- Invite codes: 16 hex characters (64 random bits), and they expire.
alter table public.spaces add column if not exists invite_expires_at timestamptz;
alter table public.spaces alter column invite_code set default substr(md5(gen_random_uuid()::text || clock_timestamp()::text), 1, 16);
alter table public.spaces alter column invite_expires_at set default now() + interval '14 days';
update public.spaces set invite_code = substr(md5(gen_random_uuid()::text || clock_timestamp()::text), 1, 16), invite_expires_at = now() + interval '14 days'
  where length(invite_code) < 16 or invite_expires_at is null;

-- Wrong invite codes, for limiting guesses. Kept for a day.
create table if not exists public.join_attempts (
  user_id uuid not null references auth.users (id) on delete cascade,
  at timestamptz not null default now()
);
create index if not exists join_attempts_user_at on public.join_attempts (user_id, at);

-- Leaving and deleting that went through (see depart_space), by the id the app chose for the
-- request. Kept until the account is deleted, so a phone that lost the answer can ask again however
-- much later. No reference to the space: it outlives a deleted one.
create table if not exists public.departures (
  user_id uuid not null references auth.users (id) on delete cascade,
  operation uuid not null,
  action text not null check (action in ('leave', 'deleteSpace')),
  space_id uuid not null,
  membership uuid not null,
  decided_at timestamptz not null default now(),
  primary key (user_id, operation)
);
create index if not exists departures_membership on public.departures (user_id, membership);

-- ---------- access ----------
-- The app reads one table directly (records, its members' rows only). Everything else goes
-- through the functions below; no table can be written directly.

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
alter table public.join_attempts enable row level security;
alter table public.departures enable row level security;

drop policy if exists "read own profile" on public.profiles;
drop policy if exists "members read their spaces" on public.spaces;
drop policy if exists "members read members" on public.space_members;

drop policy if exists "members read records" on public.records;
create policy "members read records" on public.records
  for select to authenticated using (public.is_space_member(space_id));

-- Supabase grants new tables to anon and authenticated by default; take all of it back.
revoke all on public.profiles, public.spaces, public.space_members, public.records, public.join_attempts, public.departures from anon, authenticated;
revoke all on sequence public.records_rev from anon, authenticated;
grant select on public.records to authenticated;

-- ---------- functions ----------

-- Epoch ms now (records carry client timestamps in ms).
create or replace function public.now_ms()
returns bigint
language sql
stable
set search_path = ''
as $$
  select (extract(epoch from clock_timestamp()) * 1000)::bigint;
$$;

create or replace function public.fresh_invite_code()
returns text
language sql
volatile
set search_path = ''
as $$
  select substr(md5(gen_random_uuid()::text || clock_timestamp()::text), 1, 16);
$$;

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

-- Every space this account belongs to, with its role there and the id of its stay (depart_space
-- asks for it). Only the trainer gets the invite code.
drop function if exists public.my_spaces();
create function public.my_spaces()
returns table (id uuid, name text, invite_code text, invite_expires_at timestamptz, personal boolean, trainer_email text, role text, members int, membership uuid)
language sql
stable
security definer
set search_path = ''
as $$
  select s.id, s.name,
    case when m.role = 'trainer' and not s.personal then s.invite_code end,
    case when m.role = 'trainer' and not s.personal then s.invite_expires_at end,
    s.personal, s.trainer_email, m.role,
    (select count(*)::int from public.space_members x where x.space_id = s.id),
    m.membership
  from public.space_members m
  join public.spaces s on s.id = m.space_id
  where m.user_id = auth.uid()
  order by s.personal desc, s.created_at;
$$;

-- Creates a space with the caller as trainer. A personal space is made at most once per account;
-- other spaces (one per client, at most 50) need a trainer account.
drop function if exists public.create_space(text);
drop function if exists public.create_space(text, boolean);
create function public.create_space(p_name text default 'workout guy', p_personal boolean default false)
returns table (id uuid, name text, invite_code text, invite_expires_at timestamptz, personal boolean, trainer_email text, role text, members int, membership uuid)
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
  if not p_personal and (select count(*) from public.spaces s where s.created_by = auth.uid() and not s.personal) >= 50 then
    raise exception 'you have 50 clients, the most an account can have' using errcode = '54000';
  end if;
  if length(coalesce(p_name, '')) > 80 then
    raise exception 'that name is too long' using errcode = '22023';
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

-- Joins a trainer's space as its client. Each invite code is for one client and expires after
-- two weeks. A wrong code returns nothing; after 10 wrong codes in an hour, joining is refused
-- for the rest of that hour.
drop function if exists public.join_space(text);
create function public.join_space(p_code text)
returns table (id uuid, name text, invite_code text, invite_expires_at timestamptz, personal boolean, trainer_email text, role text, members int, membership uuid)
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  s public.spaces;
  v_code text := lower(regexp_replace(coalesce(p_code, ''), '[^0-9a-zA-Z]', '', 'g'));
begin
  if auth.uid() is null then
    raise exception 'sign in first' using errcode = '28000';
  end if;
  delete from public.join_attempts a where a.at < now() - interval '1 day';
  if (select count(*) from public.join_attempts a where a.user_id = auth.uid() and a.at > now() - interval '1 hour') >= 10 then
    raise exception 'too many wrong codes. try again in an hour.' using errcode = '54000';
  end if;
  -- Locked, so a code that's being replaced (the client left or was removed) can't let anyone in,
  -- and two people can't use one code at once.
  select * into s from public.spaces sp where sp.invite_code = v_code and not sp.personal and length(v_code) = 16 for update;
  if not found then
    -- Not an exception: that would roll back the attempt we're counting.
    insert into public.join_attempts (user_id) values (auth.uid());
    return;
  end if;
  if not public.is_space_member(s.id) then
    if s.invite_expires_at < now() then
      raise exception 'that invite code has expired. ask your trainer for a new one.' using errcode = '42501';
    end if;
    if exists (select 1 from public.space_members m where m.space_id = s.id and m.role = 'client') then
      raise exception 'that invite code has already been used' using errcode = '42501';
    end if;
    insert into public.space_members (space_id, user_id, role) values (s.id, auth.uid(), 'client');
  end if;
  return query select * from public.my_spaces() ms where ms.id = s.id;
end;
$$;

-- The trainer replaces a client space's invite code (the old one stops working).
drop function if exists public.new_invite_code(uuid);
create function public.new_invite_code(p_space uuid)
returns table (id uuid, name text, invite_code text, invite_expires_at timestamptz, personal boolean, trainer_email text, role text, members int, membership uuid)
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if public.member_role(p_space) is distinct from 'trainer' or (select s.personal from public.spaces s where s.id = p_space) then
    raise exception 'only the trainer can do that' using errcode = '42501';
  end if;
  update public.spaces s set invite_code = public.fresh_invite_code(), invite_expires_at = now() + interval '14 days' where s.id = p_space;
  return query select * from public.my_spaces() ms where ms.id = p_space;
end;
$$;

-- The trainer removes the client from a space. The program stays; a new invite code replaces the old one.
drop function if exists public.remove_client(uuid);
create function public.remove_client(p_space uuid)
returns table (id uuid, name text, invite_code text, invite_expires_at timestamptz, personal boolean, trainer_email text, role text, members int, membership uuid)
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if public.member_role(p_space) is distinct from 'trainer' or (select s.personal from public.spaces s where s.id = p_space) then
    raise exception 'only the trainer can do that' using errcode = '42501';
  end if;
  delete from public.space_members m where m.space_id = p_space and m.role = 'client';
  -- Whatever the client shared with this trainer stops being shared.
  delete from public.body_shares b where b.space_id = p_space;
  update public.spaces s set invite_code = public.fresh_invite_code(), invite_expires_at = now() + interval '14 days' where s.id = p_space;
  return query select * from public.my_spaces() ms where ms.id = p_space;
end;
$$;

-- A client leaves their trainer. The trainer keeps the program and its logs; the invite code is replaced.
drop function if exists public.leave_space(uuid);
create function public.leave_space(p_space uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if public.member_role(p_space) is distinct from 'client' then
    raise exception 'only a client can leave a trainer' using errcode = '42501';
  end if;
  delete from public.space_members m where m.space_id = p_space and m.user_id = auth.uid();
  delete from public.body_shares b where b.space_id = p_space and b.user_id = auth.uid();
  update public.spaces s set invite_code = public.fresh_invite_code(), invite_expires_at = now() + interval '14 days' where s.id = p_space;
end;
$$;

-- The trainer deletes a client space and everything in it.
drop function if exists public.delete_space(uuid);
create function public.delete_space(p_space uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if public.member_role(p_space) is distinct from 'trainer' or (select s.personal from public.spaces s where s.id = p_space) then
    raise exception 'only the trainer can do that' using errcode = '42501';
  end if;
  delete from public.spaces s where s.id = p_space;
end;
$$;

-- Leaves a trainer ('leave') or deletes a client space ('deleteSpace'), so that a lost answer can
-- be asked for again. The app picks p_operation and saves it before sending. It also names the
-- space and the stay in it (my_spaces' membership) that the person was looking at.
--   * The same operation again returns the first answer and does nothing more.
--   * It acts only on that stay: never on a later one, nor another space.
--   * An operation belongs to the account that sent it. The same id from anyone else is their own
--     request, about a stay that isn't theirs, so it's refused.
--   * A second device asking about a stay that already ended this way is told it's done.
-- Accepted answers are kept until the account is deleted. A refusal isn't stored, because it can't
-- change: a stay that has ended never comes back, and its role never changes.
drop function if exists public.depart_space(uuid, text, uuid, uuid);
create function public.depart_space(p_operation uuid, p_action text, p_space uuid, p_membership uuid)
returns table (operation uuid, accepted boolean)
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_done public.departures;
  v_role text;
begin
  if auth.uid() is null then
    raise exception 'sign in first' using errcode = '28000';
  end if;
  if p_operation is null or p_space is null or p_membership is null or p_action is null or p_action not in ('leave', 'deleteSpace') then
    raise exception 'invalid request' using errcode = '22023';
  end if;
  -- One at a time per account, and after any push to the space.
  perform pg_advisory_xact_lock(hashtextextended(auth.uid()::text, 2));
  perform pg_advisory_xact_lock(hashtextextended(p_space::text, 0));

  select * into v_done from public.departures d where d.user_id = auth.uid() and d.operation = p_operation;
  if found then
    return query select p_operation, v_done.action = p_action and v_done.space_id = p_space and v_done.membership = p_membership;
    return;
  end if;

  if not exists (
    select 1 from public.departures d
    where d.user_id = auth.uid() and d.membership = p_membership and d.space_id = p_space and d.action = p_action
  ) then
    select m.role into v_role from public.space_members m
      join public.spaces s on s.id = m.space_id
      where m.space_id = p_space and m.user_id = auth.uid() and m.membership = p_membership and not s.personal;
    if v_role is distinct from (case p_action when 'leave' then 'client' else 'trainer' end) then
      return query select p_operation, false;
      return;
    end if;
    if p_action = 'leave' then
      perform public.leave_space(p_space);
    else
      perform public.delete_space(p_space);
    end if;
    insert into public.departures (user_id, operation, action, space_id, membership)
      values (auth.uid(), p_operation, p_action, p_space, p_membership);
  end if;
  return query select p_operation, true;
end;
$$;

-- Deletes this account: its own spaces (personal and client spaces it trains) with everything in
-- them, and in a trainer's space it was a client of, what it wrote is blanked to deletion markers
-- (so every device drops them): records it created, and sets, workouts and notes it was the last
-- to write. The trainer's own program stays, and forgets who changed it. The invite code it joined
-- with stops working, as when it leaves. Then the login itself. Calling it again does nothing.
drop function if exists public.delete_account();
create function public.delete_account()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_space uuid;
  v_now bigint := public.now_ms();
begin
  if auth.uid() is null then
    raise exception 'sign in first' using errcode = '28000';
  end if;
  delete from public.spaces s where s.created_by = auth.uid();
  -- Library suggestions not yet approved go; approved ones stay, with no link to the account.
  delete from public.library_exercises l where l.created_by = auth.uid() and l.status <> 'approved';
  for v_space in
    select m.space_id from public.space_members m where m.user_id = auth.uid()
    union
    select r.space_id from public.records r where r.created_by = auth.uid() or r.pushed_by = auth.uid()
    order by 1
  loop
    -- After any push in progress; one that waits for this finds it's no longer a member.
    perform pg_advisory_xact_lock(hashtextextended(v_space::text, 0));
    delete from public.space_members m where m.space_id = v_space and m.user_id = auth.uid();
    if found then
      update public.spaces s set invite_code = public.fresh_invite_code(), invite_expires_at = now() + interval '14 days' where s.id = v_space;
    end if;
    update public.records r set
      data = jsonb_strip_nulls(jsonb_build_object(
        'id', r.data->'id', 'programId', r.data->'programId', 'dayId', r.data->'dayId', 'exerciseId', r.data->'exerciseId',
        'setPlanId', r.data->'setPlanId', 'week', r.data->'week', 'setNumber', r.data->'setNumber', 'createdAt', r.data->'createdAt',
        'updatedAt', greatest(v_now, r.updated_at + 1), 'deletedAt', greatest(v_now, r.updated_at + 1))),
      updated_at = greatest(v_now, r.updated_at + 1),
      rev = nextval('public.records_rev'),
      pushed_by = null,
      created_by = null
    where r.space_id = v_space
      and (r.created_by = auth.uid() or (r.pushed_by = auth.uid() and r.kind in ('setLogs', 'workouts', 'exerciseNotes')));
    update public.records r set pushed_by = null where r.space_id = v_space and r.pushed_by = auth.uid();
  end loop;
  -- Body weight, settings and shares go with the login (cascade), but say so.
  delete from public.account_records a where a.user_id = auth.uid();
  delete from public.body_shares b where b.user_id = auth.uid();
  delete from auth.users u where u.id = auth.uid();
end;
$$;

-- Whether an account is gone, for a phone that asked to delete it and never heard back, or whose
-- sign-in stopped working: its login can't answer any more, so this needs none. It takes the
-- account's random id and says nothing else about it. An id that never existed reads as deleted.
create or replace function public.account_deleted(p_account uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select p_account is not null and not exists (select 1 from auth.users u where u.id = p_account);
$$;

-- ---------- no passwords ----------
-- The apps sign in with emailed codes and Google, but anyone with the public key can call signup
-- with somebody else's address and a password. If the owner then confirms that signup, Auth keeps
-- the password and the stranger can use it. So no account keeps a password, except those listed in
-- `password_accounts`. A list of accounts, not addresses: a stranger can't get in first with a
-- listed address. Only App Review's demo accounts are on it. scripts/app-store/passwords.sql lists
-- them and sets their passwords, in that order: one set before is gone.
-- After taking an account off the list, run this file again to clear its password.
create table if not exists public.password_accounts (
  user_id uuid primary key references auth.users (id) on delete cascade
);
alter table public.password_accounts enable row level security;
revoke all on public.password_accounts from anon, authenticated;

-- Runs as this file's owner: Auth's own database role can't read the list.
create or replace function public.clear_password()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.encrypted_password is not null
    and not exists (select 1 from public.password_accounts p where p.user_id = new.id) then
    new.encrypted_password := null;
  end if;
  return new;
end;
$$;
revoke execute on function public.clear_password() from public, anon, authenticated;

-- Replaced, not dropped first: only the table's owner, which is Auth, may drop a trigger on it.
create or replace trigger clear_password before insert or update of encrypted_password on auth.users
  for each row execute function public.clear_password();

-- Passwords from before. Signing in by code or Google never reads them.
update auth.users u set encrypted_password = null
  where u.encrypted_password is not null
    and not exists (select 1 from public.password_accounts p where p.user_id = u.id);

-- ---------- personal records ----------
-- Data that belongs to a person rather than a space: body weight entries, account settings, saved
-- timers and weekly check-ins. It follows the account whichever space a phone is showing. Only its
-- owner reads it (directly, by rev, like records) or writes it (through push_account_records,
-- last-write-wins). A client can share body weight, and separately check-ins, with the trainer of
-- a space they're a client in; each stops when they turn it off, and both when they leave or are
-- removed. The data itself stays theirs.
create table if not exists public.account_records (
  user_id uuid not null references auth.users (id) on delete cascade,
  kind text not null,
  id text not null,
  data jsonb not null,
  updated_at bigint not null,
  rev bigint not null,
  primary key (user_id, kind, id)
);
create index if not exists account_records_rev on public.account_records (user_id, rev);
alter table public.account_records drop constraint if exists account_records_kind_check;
alter table public.account_records add constraint account_records_kind_check check (kind in ('bodyEntries', 'accountSettings', 'timers', 'checkIns'));

create table if not exists public.body_shares (
  user_id uuid not null references auth.users (id) on delete cascade,
  space_id uuid not null references public.spaces (id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (user_id, space_id)
);
-- What a client shares with that space's trainer, one flag per kind of data (one row per client
-- and space, so leaving or removal ends every share at once). Rows from before the flags mean
-- body weight; nothing else is shared until the client turns it on.
alter table public.body_shares add column if not exists weight boolean not null default true;
alter table public.body_shares add column if not exists check_ins boolean not null default false;

alter table public.account_records enable row level security;
alter table public.body_shares enable row level security;
revoke all on public.account_records, public.body_shares from anon, authenticated;
grant select on public.account_records to authenticated;
drop policy if exists "owners read their records" on public.account_records;
create policy "owners read their records" on public.account_records
  for select to authenticated using (user_id = auth.uid());

-- Same rules as push_records: 500 rows a push, 10 KB a record, 20,000 records an account, and a
-- change dated more than an hour ahead takes the server's time. Returns the stored version of
-- every pushed record that lost, and every record it refused (with `refused` saying why).
drop function if exists public.push_account_records(jsonb);
create function public.push_account_records(p_rows jsonb)
returns table (kind text, id text, data jsonb, updated_at bigint, rev bigint, refused text)
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  -- Read once: every clamped row gets the same time in updated_at and in its data.
  v_now bigint := public.now_ms();
begin
  if auth.uid() is null then
    raise exception 'sign in first' using errcode = '28000';
  end if;
  if jsonb_typeof(p_rows) is distinct from 'array' then
    raise exception 'rows must be a list' using errcode = '22023';
  end if;
  if jsonb_array_length(p_rows) > 500 then
    raise exception 'too many records in one push' using errcode = '54000';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(auth.uid()::text, 1));

  create temp table if not exists pg_temp.incoming_account (kind text, id text, data jsonb, sent jsonb, updated_at bigint, refused text) on commit drop;
  truncate pg_temp.incoming_account;
  insert into pg_temp.incoming_account
    select distinct on (r.kind, r.id) r.kind, r.id, r.data, r.data, r.updated_at, null
    from jsonb_to_recordset(p_rows) as r (kind text, id text, data jsonb, updated_at bigint)
    order by r.kind, r.id, r.updated_at desc;

  -- Rows no version of the app sends: refuse the whole push.
  if exists (
    select 1 from pg_temp.incoming_account i
    where i.kind is null or i.kind not in ('bodyEntries', 'accountSettings', 'timers', 'checkIns') or i.id is null or i.data is null or i.updated_at is null
  ) then
    raise exception 'invalid record' using errcode = '22023';
  end if;
  -- A record the server won't store is refused on its own, so the rest still sync.
  update pg_temp.incoming_account i set refused = case
      when length(i.id) > 100
        or jsonb_typeof(i.data) <> 'object'
        or (i.data->>'id') is distinct from i.id
        or case when jsonb_typeof(i.data->'updatedAt') = 'number' then (i.data->>'updatedAt')::numeric <> i.updated_at else true end
        then 'invalid'
      when octet_length(i.data::text) > 10000 then 'too large'
    end
    -- Every row. (Supabase refuses an update with no where.)
    where true;
  -- A phone whose clock runs ahead would win every later conflict: the change takes the server's
  -- time instead, and the phone gets the stored copy back.
  update pg_temp.incoming_account i
    set updated_at = v_now, data = jsonb_set(i.data, '{updatedAt}', to_jsonb(v_now))
    where i.refused is null and i.updated_at > v_now + 3600000;
  if (select count(*) from public.account_records a where a.user_id = auth.uid())
     + (select count(*) from pg_temp.incoming_account i where i.refused is null and not exists (select 1 from public.account_records a where a.user_id = auth.uid() and a.kind = i.kind and a.id = i.id)) > 20000 then
    raise exception 'too many records' using errcode = '54000';
  end if;

  insert into public.account_records as cur (user_id, kind, id, data, updated_at, rev)
    select auth.uid(), i.kind, i.id, i.data, i.updated_at, nextval('public.records_rev')
    from pg_temp.incoming_account i
    where i.refused is null
  on conflict (user_id, kind, id) do update
    set data = excluded.data, updated_at = excluded.updated_at, rev = excluded.rev
    where (cur.updated_at, md5(cur.data::text)) < (excluded.updated_at, md5(excluded.data::text));

  return query
    select a.kind, a.id, a.data, a.updated_at, a.rev, null::text
    from pg_temp.incoming_account i
    join public.account_records a on a.user_id = auth.uid() and a.kind = i.kind and a.id = i.id
    where i.refused is null and (a.updated_at <> i.updated_at or a.data <> i.sent)
    union all
    select i.kind, i.id, i.sent, i.updated_at, null::bigint, i.refused
    from pg_temp.incoming_account i
    where i.refused is not null;
end;
$$;

-- The spaces this account shares its body weight with (as a client there).
drop function if exists public.my_body_shares();
create function public.my_body_shares()
returns setof uuid
language sql
stable
security definer
set search_path = ''
as $$
  select b.space_id from public.body_shares b
  join public.space_members m on m.space_id = b.space_id and m.user_id = b.user_id and m.role = 'client'
  where b.user_id = auth.uid() and b.weight;
$$;

-- The spaces this account shares its weekly check-ins with (as a client there).
drop function if exists public.my_check_in_shares();
create function public.my_check_in_shares()
returns setof uuid
language sql
stable
security definer
set search_path = ''
as $$
  select b.space_id from public.body_shares b
  join public.space_members m on m.space_id = b.space_id and m.user_id = b.user_id and m.role = 'client'
  where b.user_id = auth.uid() and b.check_ins;
$$;

-- A client turns one kind of sharing with this space's trainer on or off ('weight' or
-- 'check_ins'). The row goes when nothing is shared any more.
create or replace function public.set_share(p_space uuid, p_what text, p_on boolean)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if public.member_role(p_space) is distinct from 'client' then
    raise exception 'only a client can share with their trainer' using errcode = '42501';
  end if;
  if p_what not in ('weight', 'check_ins') then
    raise exception 'unknown share' using errcode = '22023';
  end if;
  insert into public.body_shares as b (user_id, space_id, weight, check_ins)
    values (auth.uid(), p_space, p_what = 'weight' and p_on, p_what = 'check_ins' and p_on)
  on conflict (user_id, space_id) do update
    set weight = case when p_what = 'weight' then p_on else b.weight end,
        check_ins = case when p_what = 'check_ins' then p_on else b.check_ins end;
  delete from public.body_shares b where b.user_id = auth.uid() and b.space_id = p_space and not b.weight and not b.check_ins;
end;
$$;

-- A client turns sharing their body weight with this space's trainer on or off.
drop function if exists public.set_body_share(uuid, boolean);
create function public.set_body_share(p_space uuid, p_on boolean)
returns void
language sql
security definer
set search_path = ''
as $$
  select public.set_share(p_space, 'weight', p_on);
$$;

-- A client turns sharing their weekly check-ins with this space's trainer on or off.
drop function if exists public.set_check_in_share(uuid, boolean);
create function public.set_check_in_share(p_space uuid, p_on boolean)
returns void
language sql
security definer
set search_path = ''
as $$
  select public.set_share(p_space, 'check_ins', p_on);
$$;

-- For the trainer of a client space: the client's body weight entries, if the client shares them.
-- Nothing (not an error) when they don't.
drop function if exists public.shared_body_entries(uuid);
create function public.shared_body_entries(p_space uuid)
returns table (id text, data jsonb)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if public.member_role(p_space) is distinct from 'trainer' then
    raise exception 'only the trainer can do that' using errcode = '42501';
  end if;
  return query
    select a.id, a.data
    from public.body_shares b
    join public.space_members m on m.space_id = b.space_id and m.user_id = b.user_id and m.role = 'client'
    join public.account_records a on a.user_id = b.user_id and a.kind = 'bodyEntries'
    where b.space_id = p_space and b.weight and (a.data->'deletedAt') is null
    order by a.id;
end;
$$;

-- For a trainer's clients overview, in one call: every client (of every client space this account
-- trains) who shares check-ins, with their check-ins for weeks starting on or after p_since
-- (YYYY-MM-DD), newest first; a client who shares but has none in that time comes back once with
-- a null id and data. Nothing for anyone else's clients, or clients who don't share.
drop function if exists public.shared_check_ins(text);
create function public.shared_check_ins(p_since text)
returns table (space_id uuid, id text, data jsonb)
language sql
stable
security definer
set search_path = ''
as $$
  select b.space_id, a.id, a.data
  from public.space_members t
  join public.spaces s on s.id = t.space_id and not s.personal
  join public.body_shares b on b.space_id = t.space_id and b.check_ins
  join public.space_members m on m.space_id = b.space_id and m.user_id = b.user_id and m.role = 'client'
  left join public.account_records a on a.user_id = b.user_id and a.kind = 'checkIns'
    and coalesce(jsonb_typeof(a.data->'deletedAt'), 'null') = 'null'
    and (a.data->>'weekStart') >= coalesce(p_since, '')
  where t.user_id = auth.uid() and t.role = 'trainer'
  order by b.space_id, a.data->>'weekStart' desc nulls last
  limit 1000;
$$;

-- ---------- shared exercise library ----------
-- Anyone signed in can suggest an exercise (a name, how it's logged, and optional muscles and
-- equipment from fixed lists). Suggestions wait for review; only accounts in `library_admins`
-- approve them. Everyone sees approved entries and their own pending ones. Who suggested an
-- entry is never shown to anyone, admins included. Make yourself an admin in the SQL editor:
--   insert into public.library_admins (user_id) select id from auth.users where email = 'you@example.com';

create table if not exists public.library_exercises (
  id uuid primary key default gen_random_uuid(),
  key text not null,
  name text not null,
  metric text not null check (metric in ('weight_reps', 'reps_only', 'time')),
  muscles text[] not null default '{}',
  equipment text[] not null default '{}',
  status text not null default 'pending' check (status in ('pending', 'approved', 'rejected')),
  created_by uuid references auth.users (id) on delete set null,
  created_at timestamptz not null default now(),
  reviewed_at timestamptz
);
create unique index if not exists library_exercises_approved_key on public.library_exercises (key) where status = 'approved';
-- How many of `muscles`, counted from the front, are main ones.
alter table public.library_exercises add column if not exists mains integer not null default 1;
-- Optional how-to instructions: { setup, steps, cues, mistakes }, checked by library_clean_howto.
alter table public.library_exercises add column if not exists howto jsonb;
do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'library_exercises_howto_check') then
    alter table public.library_exercises add constraint library_exercises_howto_check
      check (howto is null or (jsonb_typeof(howto) = 'object' and octet_length(howto::text) <= 4000));
  end if;
end $$;
create index if not exists library_exercises_by_user on public.library_exercises (created_by, created_at);
create index if not exists library_exercises_pending on public.library_exercises (created_at) where status = 'pending';

create table if not exists public.library_admins (
  user_id uuid primary key references auth.users (id) on delete cascade
);

alter table public.library_exercises enable row level security;
alter table public.library_admins enable row level security;
revoke all on public.library_exercises, public.library_admins from anon, authenticated;

-- Same exercise whatever the capitalization or spacing (the app's libraryKey).
create or replace function public.library_key(p_name text)
returns text
language sql
immutable
set search_path = ''
as $$
  select lower(regexp_replace(btrim(p_name), '\s+', ' ', 'g'));
$$;

create or replace function public.library_is_admin()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (select 1 from public.library_admins a where a.user_id = auth.uid());
$$;

-- Checks and tidies a how-to object (setup/steps/cues/mistakes); empty returns null, anything bad raises 22023.
create or replace function public.library_clean_howto(p_howto jsonb)
returns jsonb
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_sec record;
  v_raw jsonb;
  v_elem jsonb;
  v_line text;
  v_arr jsonb;
  v_out jsonb := '{}'::jsonb;
  v_total integer := 0;
begin
  if p_howto is null or p_howto = 'null'::jsonb then
    return null;
  end if;
  if jsonb_typeof(p_howto) <> 'object' then
    raise exception 'how-to must be an object' using errcode = '22023';
  end if;
  if exists (select 1 from jsonb_object_keys(p_howto) k where k not in ('setup', 'steps', 'cues', 'mistakes')) then
    raise exception 'unknown how-to section' using errcode = '22023';
  end if;
  for v_sec in select * from (values ('setup', 3), ('steps', 5), ('cues', 4), ('mistakes', 3)) as t (k, lim) loop
    v_raw := p_howto -> v_sec.k;
    v_arr := '[]'::jsonb;
    if v_raw is not null and v_raw <> 'null'::jsonb then
      if jsonb_typeof(v_raw) <> 'array' or jsonb_array_length(v_raw) > v_sec.lim then
        raise exception 'invalid how-to section %', v_sec.k using errcode = '22023';
      end if;
      for v_elem in select * from jsonb_array_elements(v_raw) loop
        if jsonb_typeof(v_elem) <> 'string' then
          raise exception 'how-to lines must be text' using errcode = '22023';
        end if;
        v_line := btrim(v_elem #>> '{}');
        if length(v_line) < 1 or length(v_line) > 120 or v_line ~ '[[:cntrl:]]' then
          raise exception 'how-to lines are 1-120 characters of plain text' using errcode = '22023';
        end if;
        if v_line ~* '(://|\mwww\.)' then
          raise exception 'how-tos cannot contain links' using errcode = '22023';
        end if;
        v_total := v_total + length(v_line);
        v_arr := v_arr || to_jsonb(v_line);
      end loop;
    end if;
    v_out := v_out || jsonb_build_object(v_sec.k, v_arr);
  end loop;
  if v_total = 0 then
    return null;
  end if;
  if v_total > 1200 then
    raise exception 'how-to is too long' using errcode = '22023';
  end if;
  return v_out;
end;
$$;

-- Checks and tidies a suggestion; raises on anything outside the fixed lists or limits.
drop function if exists public.library_clean(text, text, text[], text[]);
drop function if exists public.library_clean(text, text, text[], text[], integer);
create or replace function public.library_clean(p_name text, p_metric text, p_muscles text[], p_equipment text[], p_mains integer, p_howto jsonb default null)
returns table (name text, metric text, muscles text[], equipment text[], mains integer, howto jsonb)
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_name text := regexp_replace(btrim(coalesce(p_name, '')), '\s+', ' ', 'g');
  -- Without repeats but in the order given: the first p_mains are the main muscles.
  v_muscles text[] := array(select m from unnest(p_muscles) with ordinality as t (m, i) group by m order by min(i));
  v_equipment text[] := array(select distinct unnest(coalesce(p_equipment, '{}')) order by 1);
  v_howto jsonb := public.library_clean_howto(p_howto);
begin
  if length(v_name) < 2 or length(v_name) > 60 or v_name !~ '^[[:alnum:] ''()/&.,+-]+$' then
    raise exception 'exercise names are 2-60 letters, numbers, spaces and simple punctuation' using errcode = '22023';
  end if;
  if p_metric is null or p_metric not in ('weight_reps', 'reps_only', 'time') then
    raise exception 'unknown metric' using errcode = '22023';
  end if;
  if cardinality(v_muscles) > 6 or not v_muscles <@ array['chest', 'shoulders', 'front delts', 'side delts', 'rear delts', 'biceps', 'triceps', 'forearms', 'traps', 'upper back', 'lats', 'lower back',
      'abs', 'obliques', 'glutes', 'quads', 'hamstrings', 'adductors', 'abductors', 'calves', 'cardio'] then
    raise exception 'unknown muscle' using errcode = '22023';
  end if;
  if cardinality(v_equipment) > 4 or not v_equipment <@ array['barbell', 'dumbbell', 'kettlebell', 'cable', 'machine', 'bodyweight', 'band', 'bench',
      'pull-up bar', 'cardio machine', 'other'] then
    raise exception 'unknown equipment' using errcode = '22023';
  end if;
  -- At least one main muscle, at most all of them; a repeated one counts once.
  return query select v_name, p_metric, v_muscles, v_equipment,
    greatest(1, (select count(distinct m)::integer from unnest(p_muscles) with ordinality as t (m, i) where i <= p_mains)),
    v_howto;
end;
$$;

-- Approved entries and this account's own pending ones.
drop function if exists public.library_list();
create function public.library_list()
returns table (id uuid, name text, metric text, muscles text[], equipment text[], status text, mine boolean, mains integer, howto jsonb)
language sql
stable
security definer
set search_path = ''
as $$
  select l.id, l.name, l.metric, l.muscles, l.equipment, l.status, l.created_by is not distinct from auth.uid() and auth.uid() is not null, l.mains, l.howto
  from public.library_exercises l
  where l.status = 'approved' or (l.status = 'pending' and l.created_by = auth.uid())
  order by l.name;
$$;

-- Suggests an exercise. If it's already approved, or this account already suggested it, that
-- entry comes back instead of a new one (re-submitting a pending entry with a how-to updates its
-- how-to). Limits: 20 suggestions a day, 100 waiting at once.
drop function if exists public.library_submit(text, text, text[], text[]);
drop function if exists public.library_submit(text, text, text[], text[], integer);
drop function if exists public.library_submit(text, text, text[], text[], integer, jsonb);
create function public.library_submit(p_name text, p_metric text, p_muscles text[] default '{}', p_equipment text[] default '{}', p_mains integer default 1, p_howto jsonb default null)
returns table (id uuid, name text, metric text, muscles text[], equipment text[], status text, mine boolean, mains integer, howto jsonb)
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  c record;
  existing public.library_exercises;
  v_key text;
begin
  if auth.uid() is null then
    raise exception 'sign in first' using errcode = '28000';
  end if;
  select * into c from public.library_clean(p_name, p_metric, p_muscles, p_equipment, p_mains, p_howto);
  v_key := public.library_key(c.name);
  -- One at a time per account, so the limits can't be raced.
  perform pg_advisory_xact_lock(hashtextextended('library:' || auth.uid()::text, 0));
  select * into existing
    from public.library_exercises l
    where l.key = v_key and (l.status = 'approved' or (l.status = 'pending' and l.created_by = auth.uid()))
    order by l.status = 'approved' desc
    limit 1;
  if found then
    if existing.status = 'pending' and existing.created_by = auth.uid() and c.howto is not null then
      update public.library_exercises x set howto = c.howto where x.id = existing.id;
      existing.howto := c.howto;
    end if;
    return query select existing.id, existing.name, existing.metric, existing.muscles, existing.equipment, existing.status,
      existing.created_by is not distinct from auth.uid(), existing.mains, existing.howto;
    return;
  end if;
  if (select count(*) from public.library_exercises l where l.created_by = auth.uid() and l.created_at > now() - interval '1 day') >= 20 then
    raise exception 'that''s a lot of new exercises today. try again tomorrow' using errcode = '54000';
  end if;
  if (select count(*) from public.library_exercises l where l.created_by = auth.uid() and l.status = 'pending') >= 100 then
    raise exception 'too many exercises waiting for review' using errcode = '54000';
  end if;
  return query
    insert into public.library_exercises as l (key, name, metric, muscles, mains, equipment, howto, created_by)
    values (v_key, c.name, c.metric, c.muscles, c.mains, c.equipment, c.howto, auth.uid())
    returning l.id, l.name, l.metric, l.muscles, l.equipment, l.status, true, l.mains, l.howto;
end;
$$;

-- For admins: suggestions waiting for review, oldest first, with how many accounts suggested
-- the same name. Nothing says who suggested them.
drop function if exists public.library_pending();
create function public.library_pending()
returns table (id uuid, name text, metric text, muscles text[], equipment text[], suggested_by bigint, created_at timestamptz, mains integer, howto jsonb)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.library_is_admin() then
    raise exception 'only library admins can review' using errcode = '42501';
  end if;
  return query
    select distinct on (l.key) l.id, l.name, l.metric, l.muscles, l.equipment,
      count(*) over (partition by l.key), min(l.created_at) over (partition by l.key), l.mains, l.howto
    from public.library_exercises l
    where l.status = 'pending'
    order by l.key, (l.howto is null), l.created_at
    limit 200;
end;
$$;

-- For admins: approve a suggestion (optionally fixing its name, metric, muscles, equipment or
-- how-to) or reject it. Works on approved entries too, to correct or withdraw them. Approving
-- settles every pending suggestion of the same name; they're folded into the approved one.
drop function if exists public.library_review(uuid, boolean, text, text, text[], text[]);
drop function if exists public.library_review(uuid, boolean, text, text, text[], text[], integer);
drop function if exists public.library_review(uuid, boolean, text, text, text[], text[], integer, jsonb, boolean);
create function public.library_review(
  p_id uuid,
  p_approve boolean,
  p_name text default null,
  p_metric text default null,
  p_muscles text[] default null,
  p_equipment text[] default null,
  p_mains integer default null,
  p_howto jsonb default null,
  p_drop_howto boolean default false
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  l public.library_exercises;
  c record;
  v_key text;
  v_howto jsonb;
begin
  if not public.library_is_admin() then
    raise exception 'only library admins can review' using errcode = '42501';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('library:review', 0));
  select * into l from public.library_exercises x where x.id = p_id;
  if not found then
    raise exception 'no such exercise' using errcode = 'P0002';
  end if;
  if not p_approve then
    update public.library_exercises x set status = 'rejected', reviewed_at = now()
    where x.id = p_id or (l.status = 'pending' and x.status = 'pending' and x.key = l.key);
    return;
  end if;
  v_howto := case when p_drop_howto then null when p_howto is not null then p_howto else l.howto end;
  select * into c from public.library_clean(coalesce(p_name, l.name), coalesce(p_metric, l.metric), coalesce(p_muscles, l.muscles), coalesce(p_equipment, l.equipment),
    -- Older apps don't send p_mains: the count stands unless the muscles changed.
    coalesce(p_mains, case when p_muscles is null or p_muscles = l.muscles then l.mains else 1 end),
    v_howto);
  v_key := public.library_key(c.name);
  if exists (select 1 from public.library_exercises x where x.key = v_key and x.status = 'approved' and x.id <> p_id) then
    raise exception 'an approved exercise already has that name' using errcode = '23505';
  end if;
  update public.library_exercises x set status = 'rejected', reviewed_at = now()
  where x.status = 'pending' and x.id <> p_id and (x.key = l.key or x.key = v_key);
  update public.library_exercises x set key = v_key, name = c.name, metric = c.metric, muscles = c.muscles, mains = c.mains, equipment = c.equipment,
    howto = c.howto, status = 'approved', reviewed_at = now()
  where x.id = p_id;
end;
$$;

-- When someone last set or cleared a set plan's goal by hand (`overrideAt`), or 0 if nobody has
-- since goals got a time of their own.
create or replace function public.goal_time(p_plan jsonb) returns numeric
language sql immutable set search_path = '' as $$
  select case when jsonb_typeof(p_plan->'overrideAt') = 'number' then (p_plan->>'overrideAt')::numeric else 0 end;
$$;

-- p_rows: [{ "kind": "...", "id": "...", "data": {...}, "updated_at": 123 }, ...]
-- Returns the stored version of every pushed record that lost (an older or tied write, a
-- client's edit narrowed to what it may change, a set plan merged with a goal set elsewhere, or
-- one dated ahead and given the server's time),
-- so the device takes the stored version. Also returns every record it refused (malformed, or
-- over 100 KB) as sent, with `refused` saying why; the rest of the push still lands.
-- Limits: 500 rows a push, 100,000 records a space, and no timestamps more than an hour ahead
-- (a far-future one would win every later conflict).
drop function if exists public.push_records(uuid, jsonb);
create function public.push_records(p_space uuid, p_rows jsonb)
returns table (kind text, id text, data jsonb, updated_at bigint, rev bigint, refused text)
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_role text := public.member_role(p_space);
  -- Read once: every clamped row gets the same time in updated_at and in its data.
  v_now bigint := public.now_ms();
begin
  if v_role is null then
    raise exception 'not a member of this space' using errcode = '42501';
  end if;
  if jsonb_typeof(p_rows) is distinct from 'array' then
    raise exception 'rows must be a list' using errcode = '22023';
  end if;
  if jsonb_array_length(p_rows) > 500 then
    raise exception 'too many records in one push' using errcode = '54000';
  end if;
  -- Clients log sets and workouts (and note how an exercise went); goals move with their logs (set plans), and they can add a set
  -- or an exercise mid-workout. They also choose which program is active, up next or ended
  -- (programStates), and can lengthen a program by whole cycles (see below). Programs' contents
  -- and their days are the trainer's, except one-off workouts (see below).
  if v_role = 'client'
     and exists (select 1 from jsonb_array_elements(p_rows) e where e->>'kind' not in ('setLogs', 'setPlans', 'exerciseNotes', 'workouts', 'exercises', 'programStates', 'programs', 'days')) then
    raise exception 'only the trainer can change programs' using errcode = '42501';
  end if;
  -- ...and a client can't make a program, only lengthen one that exists. The one exception is the
  -- space's hidden program of one-off workouts, whose id is always 'one-offs'.
  if v_role = 'client'
     and exists (
       select 1 from jsonb_array_elements(p_rows) e
       where e->>'kind' = 'programs'
         and e->>'id' <> 'one-offs'
         and not exists (select 1 from public.records r where r.space_id = p_space and r.kind = 'programs' and r.id = e->>'id')
     ) then
    raise exception 'only the trainer can change programs' using errcode = '42501';
  end if;
  -- One push per space at a time, so revisions commit in order.
  perform pg_advisory_xact_lock(hashtextextended(p_space::text, 0));
  -- They may have left or deleted their account, or the space may be gone, while this waited for its
  -- turn (see depart_space and delete_account). Nothing they sent may land after that.
  if public.member_role(p_space) is distinct from v_role then
    raise exception 'not a member of this space' using errcode = '42501';
  end if;

  create temp table if not exists pg_temp.incoming (kind text, id text, data jsonb, sent jsonb, updated_at bigint, refused text) on commit drop;
  truncate pg_temp.incoming;
  insert into pg_temp.incoming
    select distinct on (r.kind, r.id) r.kind, r.id, r.data, r.data, r.updated_at, null
    from jsonb_to_recordset(p_rows) as r (kind text, id text, data jsonb, updated_at bigint)
    order by r.kind, r.id, r.updated_at desc;

  -- Rows no version of the app sends: refuse the whole push.
  if exists (select 1 from pg_temp.incoming i where i.kind is null or i.id is null or i.data is null or i.updated_at is null) then
    raise exception 'invalid record' using errcode = '22023';
  end if;
  -- A record the server won't store is refused on its own, so the rest still sync.
  update pg_temp.incoming i set refused = case
      when length(i.id) > 100
        or jsonb_typeof(i.data) <> 'object'
        or (i.data->>'id') is distinct from i.id
        or case when jsonb_typeof(i.data->'updatedAt') = 'number' then (i.data->>'updatedAt')::numeric <> i.updated_at else true end
        then 'invalid'
      when octet_length(i.data::text) > 100000 then 'too large'
    end
    -- Every row. (Supabase refuses an update with no where.)
    where true;
  -- A phone whose clock runs ahead would win every later conflict: the change takes the server's
  -- time instead, and the phone gets the stored copy back.
  update pg_temp.incoming i
    set updated_at = v_now, data = jsonb_set(i.data, '{updatedAt}', to_jsonb(v_now))
    where i.refused is null and i.updated_at > v_now + 3600000;
  -- So does a goal set by hand, but it never gets a time before the stored goal it replaces.
  update pg_temp.incoming i
    set data = jsonb_set(i.data, '{overrideAt}', to_jsonb(greatest(v_now, 1 + coalesce(
      (select public.goal_time(r.data) from public.records r where r.space_id = p_space and r.kind = i.kind and r.id = i.id), 0))))
    where i.refused is null and i.kind = 'setPlans' and public.goal_time(i.data) > v_now + 3600000;
  if (select count(*) from public.records r where r.space_id = p_space)
     + (select count(*) from pg_temp.incoming i where i.refused is null and not exists (select 1 from public.records r where r.space_id = p_space and r.kind = i.kind and r.id = i.id)) > 100000 then
    raise exception 'this space is full' using errcode = '54000';
  end if;

  -- A client's days must be one-off workouts (days of the 'one-offs' program), and stay so. A
  -- change to any other day keeps the stored one (sent back, so the phone takes it), and a new one
  -- is refused on its own; either way the rest of the push still lands.
  if v_role = 'client' then
    update pg_temp.incoming i set data = r.data, updated_at = r.updated_at
      from public.records r
      where i.refused is null and i.kind = 'days' and r.space_id = p_space and r.kind = 'days' and r.id = i.id
        and ((r.data->>'programId') is distinct from 'one-offs' or (i.data->>'programId') is distinct from 'one-offs');
    update pg_temp.incoming i set refused = 'only the trainer can change programs'
      where i.refused is null and i.kind = 'days' and (i.data->>'programId') is distinct from 'one-offs'
        and not exists (select 1 from public.records r where r.space_id = p_space and r.kind = 'days' and r.id = i.id);
  end if;

  -- Workout notes are the client's own words in a client's space: the trainer answers them with a
  -- note reply (noteReplies, which only the trainer writes, see above) instead. Refused on its own,
  -- so a trainer logging sets for a client still syncs the sets. The trainer's personal space is
  -- theirs, notes and all.
  if v_role = 'trainer' and not (select s.personal from public.spaces s where s.id = p_space) then
    update pg_temp.incoming i set refused = 'only your client writes their workout notes'
      where i.refused is null and i.kind = 'exerciseNotes';
  end if;

  -- A client may add cycles to a program: keep the stored program and take only a longer length
  -- (never shorter, at most 104 weeks) and, if it had none, the cycle length it was measured by.
  if v_role = 'client' then
    update pg_temp.incoming i
      set data = r.data || jsonb_strip_nulls(jsonb_build_object(
        'weeks', least(104, greatest((r.data->>'weeks')::numeric, case when jsonb_typeof(i.data->'weeks') = 'number' then (i.data->>'weeks')::numeric else 0 end)),
        'cycleWeeks', coalesce(r.data->'cycleWeeks', case when jsonb_typeof(i.data->'cycleWeeks') = 'number' then i.data->'cycleWeeks' end),
        'updatedAt', i.data->'updatedAt'))
      from public.records r
      where i.kind = 'programs' and r.space_id = p_space and r.kind = 'programs' and r.id = i.id;
  end if;

  -- A client may add a set to the trainer's exercises (per-week set counts) but not change
  -- anything else about them: keep the stored exercise and take only its set counts.
  if v_role = 'client' then
    update pg_temp.incoming i
      set data = r.data || jsonb_build_object('weekSetCounts', coalesce(i.data->'weekSetCounts', '{}'::jsonb), 'updatedAt', i.data->'updatedAt')
      from public.records r
      where i.kind = 'exercises' and r.space_id = p_space and r.kind = 'exercises' and r.id = i.id
        and r.created_by is distinct from auth.uid();
  end if;

  -- A set plan holds the goals the app works out and the goal someone set by hand (`override`).
  -- Working goals out again makes the whole row newer without anyone choosing a goal. So a merged
  -- row takes its goal from whoever chose last and the rest from the newer row, and it's dated
  -- after both, so it replaces them on every phone. Same time but another goal: an app from before
  -- goal times changed it and kept the time it found, so the newer row's goal gets that row's time.
  -- A removed set isn't merged, and a goal chosen before its set was planned again stays behind.
  -- The cases are in fixtures/replication/goal-merge.json, for every place that merges set plans.
  update pg_temp.incoming i
    set updated_at = m.updated_at,
      data = (m.base - 'override' - 'overrideAt')
        || case when jsonb_typeof(m.goal) = 'object' then jsonb_build_object('override', m.goal) else '{}'::jsonb end
        || jsonb_build_object('overrideAt', m.goal_at, 'updatedAt', m.updated_at)
    from (
      select p.id, greatest(p.updated_at, r.updated_at) + 1 as updated_at,
        case when c.newer then p.data else r.data end as base,
        case when c.sent_at > c.stored_at or (c.sent_at = c.stored_at and c.newer) then p.data else r.data end->'override' as goal,
        case when c.sent_at = c.stored_at then greatest(p.updated_at, r.updated_at, c.sent_at + 1) else greatest(c.sent_at, c.stored_at) end as goal_at
      from pg_temp.incoming p
      join public.records r on r.space_id = p_space and r.kind = 'setPlans' and r.id = p.id
      cross join lateral (
        select (p.updated_at, md5(p.data::text)) > (r.updated_at, md5(r.data::text)) as newer,
          public.goal_time(p.data) as sent_at, public.goal_time(r.data) as stored_at
      ) c
      where p.kind = 'setPlans' and p.refused is null
        and p.data->>'deletedAt' is null and r.data->>'deletedAt' is null
        and (p.data->'createdAt' is not distinct from r.data->'createdAt'
          or to_jsonb(greatest(c.sent_at, c.stored_at)) > case when c.newer then p.data else r.data end->'createdAt')
        and case when c.sent_at = c.stored_at
          then c.sent_at > 0 and nullif(p.data->'override', 'null'::jsonb) is distinct from nullif(r.data->'override', 'null'::jsonb)
          else (c.sent_at > c.stored_at) <> c.newer end
    ) m
    where i.kind = 'setPlans' and i.id = m.id;

  insert into public.records as cur (space_id, kind, id, data, updated_at, rev, pushed_by, created_by)
    select p_space, i.kind, i.id, i.data, i.updated_at, nextval('public.records_rev'), auth.uid(), auth.uid()
    from pg_temp.incoming i
    where i.refused is null
  on conflict (space_id, kind, id) do update
    set data = excluded.data, updated_at = excluded.updated_at, rev = excluded.rev, pushed_by = excluded.pushed_by
    where (cur.updated_at, md5(cur.data::text)) < (excluded.updated_at, md5(excluded.data::text));

  return query
    select r.kind, r.id, r.data, r.updated_at, r.rev, null::text
    from pg_temp.incoming i
    join public.records r on r.space_id = p_space and r.kind = i.kind and r.id = i.id
    where i.refused is null and (r.updated_at <> i.updated_at or r.data <> i.sent)
    union all
    select i.kind, i.id, i.sent, i.updated_at, null::bigint, i.refused
    from pg_temp.incoming i
    where i.refused is not null;
end;
$$;

do $$
declare
  f text;
begin
  foreach f in array array[
    'public.is_space_member(uuid)', 'public.member_role(uuid)', 'public.my_account_type()', 'public.set_account_type(text)',
    'public.my_spaces()', 'public.create_space(text, boolean)', 'public.join_space(text)', 'public.new_invite_code(uuid)',
    'public.remove_client(uuid)', 'public.leave_space(uuid)', 'public.delete_space(uuid)', 'public.depart_space(uuid, text, uuid, uuid)', 'public.delete_account()',
    'public.push_records(uuid, jsonb)', 'public.library_is_admin()', 'public.library_list()',
    'public.library_submit(text, text, text[], text[], integer, jsonb)', 'public.library_pending()',
    'public.library_review(uuid, boolean, text, text, text[], text[], integer, jsonb, boolean)',
    'public.push_account_records(jsonb)', 'public.my_body_shares()', 'public.set_body_share(uuid, boolean)',
    'public.shared_body_entries(uuid)', 'public.my_check_in_shares()', 'public.set_check_in_share(uuid, boolean)',
    'public.shared_check_ins(text)'
  ] loop
    execute format('revoke execute on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated', f);
  end loop;
  -- Asked without a sign-in: the account in question may no longer have one.
  revoke execute on function public.account_deleted(uuid) from public;
  grant execute on function public.account_deleted(uuid) to anon, authenticated;
  -- Helpers, not called by the app.
  revoke execute on function public.now_ms() from public, anon, authenticated;
  revoke execute on function public.goal_time(jsonb) from public, anon, authenticated;
  revoke execute on function public.fresh_invite_code() from public, anon, authenticated;
  revoke execute on function public.library_key(text) from public, anon, authenticated;
  revoke execute on function public.library_clean_howto(jsonb) from public, anon, authenticated;
  revoke execute on function public.library_clean(text, text, text[], text[], integer, jsonb) from public, anon, authenticated;
  revoke execute on function public.set_share(uuid, text, boolean) from public, anon, authenticated;
end $$;
