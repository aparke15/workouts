-- #111 experiment, loaded only after install.ts has checked both clients
-- in a disposable PGlite or native loopback Supabase stack.
-- This file is not a Supabase migration.
create function public.goal_protocol()
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('server', 2,
    'web', (select version from workout_draft.releases where client = 'web'),
    'iphone', (select version from workout_draft.releases where client = 'iphone'));
$$;
revoke all on function public.goal_protocol() from public, anon;
grant execute on function public.goal_protocol() to authenticated;

create function workout_draft.require_update(p_version integer)
returns void language plpgsql stable set search_path = '' as $$
begin
  if p_version is distinct from 2 or
     public.goal_protocol() <> '{"server":2,"web":2,"iphone":2}'::jsonb then
    raise exception 'update required before syncing' using errcode = 'P1100';
  end if;
end;
$$;

-- Refuse installation before replacing either access path. Check again
-- in every operation so that a withdrawn client pauses already open apps.
do $$ begin perform workout_draft.require_update(2); end $$;

-- A v1 reader can replace an offline manual edit even without pushing.
-- Version the download too, keeping the same membership and cursor rules.
revoke select on public.records from authenticated;
create function public.pull_goal_records(p_space uuid, p_version integer, p_after bigint, p_limit integer, p_kinds text[])
returns table (kind text, id text, data jsonb, updated_at bigint, rev bigint)
language plpgsql stable security definer set search_path = '' as $$
begin
  perform workout_draft.require_update(p_version);
  if public.member_role(p_space) is null then
    raise exception 'not a member of this space' using errcode = '42501';
  end if;
  if p_limit is null or p_limit not between 1 and 1000 or p_after is null or p_after < 0 then
    raise exception 'invalid page' using errcode = '22023';
  end if;
  return query select r.kind, r.id, r.data, r.updated_at, r.rev from public.records r
    where r.space_id = p_space and r.kind = any(p_kinds) and r.rev > p_after
    order by r.rev limit p_limit;
end;
$$;
revoke all on function public.pull_goal_records(uuid, integer, bigint, integer, text[]) from public, anon;
grant execute on function public.pull_goal_records(uuid, integer, bigint, integer, text[]) to authenticated;

-- Context for an ordinary conflict, read from one snapshot. An edit to
-- the units, exercise, day or program invalidates the decision even when
-- the plan itself has not been touched. Never return unrelated programs.
create function public.goal_context(p_space uuid, p_id text, p_version integer)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  role_name text := public.member_role(p_space);
begin
  perform workout_draft.require_update(p_version);
  if role_name is null then
    raise exception 'not a member of this space' using errcode = '42501';
  end if;
  return (
    select jsonb_build_object(
      'plan', s.data, 'rev', s.rev, 'exercise', e.data, 'day', d.data, 'program', p.data,
      'binding', jsonb_build_object('role', role_name, 'program', p.rev, 'day', d.rev, 'exercise', e.rev))
    from public.records s
    left join public.records e on e.space_id = s.space_id and e.kind = 'exercises' and e.id = s.data->>'exerciseId'
    left join public.records d on d.space_id = s.space_id and d.kind = 'days' and d.id = e.data->>'dayId'
    left join public.records p on p.space_id = s.space_id and p.kind = 'programs' and p.id = s.data->>'programId'
    where s.space_id = p_space and s.kind = 'setPlans' and s.id = p_id);
end;
$$;
revoke all on function public.goal_context(uuid, text, integer) from public, anon;
grant execute on function public.goal_context(uuid, text, integer) to authenticated;

-- Preserve the real RPC's membership, row limits, clock bound, role rules
-- and generated-row winner. Only the new entry point may call the old one.
alter function public.push_records(uuid, jsonb) rename to draft_push_v1;
revoke all on function public.draft_push_v1(uuid, jsonb) from public, anon, authenticated;

create function public.push_records(p_space uuid, p_rows jsonb, p_version integer default null,
                                    p_review jsonb default null)
returns table (kind text, id text, data jsonb, updated_at bigint, rev bigint, refused text, review jsonb)
language plpgsql security definer set search_path = '' as $$
#variable_conflict use_column
declare
  old_rows jsonb;
  entry record;
  stored record;
  previous jsonb;
  a jsonb;
  b jsonb;
  selected jsonb;
  merged jsonb;
  n bigint := public.now_ms();
  choice_time bigint;
  decisions jsonb;
  decision jsonb;
  pending_review jsonb;
  resolved integer := 0;
begin
  perform workout_draft.require_update(p_version);
  if public.member_role(p_space) is null then
    raise exception 'not a member of this space' using errcode = '42501';
  end if;
  if jsonb_typeof(p_rows) is distinct from 'array' or jsonb_array_length(p_rows) > 500 then
    raise exception 'invalid batch' using errcode = '22023';
  end if;
  decisions := case when p_review is null then '[]'::jsonb
                    when jsonb_typeof(p_review) = 'array' then p_review
                    else jsonb_build_array(p_review) end;
  if p_review is not null and jsonb_array_length(decisions) not between 1 and jsonb_array_length(p_rows) then
    raise exception 'review changed' using errcode = 'P1112';
  end if;
  if p_review is not null and public.member_role(p_space) <> 'trainer' then
    raise exception 'only the program owner can settle goals' using errcode = '42501';
  end if;
  -- The original RPC keeps only one row per id. Two edits for the same
  -- plan in a single push could otherwise bypass manual-choice review.
  if exists (select 1 from jsonb_array_elements(p_rows) e where e->>'kind' = 'setPlans'
             group by e->>'id' having count(*) > 1) then
    raise exception 'duplicate plan' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(p_space::text, 0));
  -- Validate against the original records before the ordinary upsert
  -- stages its winner. A review cannot also change its own context.
  if p_review is not null and (
    jsonb_array_length(decisions) <> jsonb_array_length(p_rows)
    or exists (select 1 from jsonb_array_elements(p_rows) e where e->>'kind' is distinct from 'setPlans')
    or exists (select 1 from jsonb_array_elements(decisions) c
      where c ? 'binding' and (c->'binding' is distinct from
        public.goal_context(p_space, c->'local'->>'id', p_version)->'binding'))) then
    raise exception 'review changed' using errcode = 'P1112';
  end if;
  select jsonb_object_agg(r.id, jsonb_build_object('data', r.data, 'rev', r.rev)) into old_rows
    from public.records r
    where r.space_id = p_space and r.kind = 'setPlans'
    and r.id in (select e->>'id' from jsonb_array_elements(p_rows) e where e->>'kind' = 'setPlans');

  -- The normal row merge and our decision are in this one transaction.
  -- Roll back the inner transaction before returning a typed, private
  -- comparison. No workout data is ever attached to an SQL exception.
  begin
  perform 1 from public.draft_push_v1(p_space, p_rows);
  for entry in select i.* from pg_temp.incoming i
               where i.kind = 'setPlans' and i.refused is null order by i.id
  loop
    previous := old_rows->entry.id;
    a := entry.data;
    b := previous->'data';
    select r.data, r.updated_at into strict stored from public.records r
      where r.space_id = p_space and r.kind = 'setPlans' and r.id = entry.id;
    if a->>'deletedAt' is not null then continue; end if;
    -- Missing means old or unknown. Zero is reserved for a newly generated
    -- slot that has never received an explicit set or clear.
    if a ? 'overrideAt' then
      if jsonb_typeof(a->'overrideAt') <> 'number' or (a->>'overrideAt') !~ '^[0-9]+$'
         or (a->>'overrideAt')::numeric > 9007199254740991
         or (a->>'overrideAt' = '0' and a->>'override' is not null) then
        raise exception 'invalid override time' using errcode = '22023';
      end if;
      if (a->>'overrideAt')::bigint > n + 3600000 then
        a := jsonb_set(a, '{overrideAt}', to_jsonb(n));
      end if;
    end if;
    selected := a;
    if b is not null then
      -- Never reattach a choice to a deletion or a newly created slot.
      if b->>'deletedAt' is not null or
        (b->'programId', b->'exerciseId', b->'week', b->'setNumber', b->'createdAt')
          is distinct from
        (a->'programId', a->'exerciseId', a->'week', a->'setNumber', a->'createdAt') then
        if stored.data <> entry.data then continue; end if;
      elsif coalesce(a->'override', 'null') <> coalesce(b->'override', 'null') and
        (not a ? 'overrideAt' or not b ? 'overrideAt' or a->'overrideAt' = b->'overrideAt') then
        if p_review is null then
          pending_review := jsonb_build_object('local', entry.sent, 'remote', b, 'rev', previous->'rev');
          raise exception 'review manual goal' using errcode = 'P1111';
        end if;
        select value into decision from jsonb_array_elements(decisions)
          where value->'local'->>'id' = entry.id;
        if decision->'local' is distinct from entry.sent or decision->'remote' is distinct from b
            or decision->'rev' is distinct from previous->'rev'
            or decision->>'side' is null or decision->>'side' not in ('local', 'remote') then
          raise exception 'review changed' using errcode = 'P1112';
        end if;
        resolved := resolved + 1;
        choice_time := greatest(n, (a->>'overrideAt')::bigint + 1, (b->>'overrideAt')::bigint + 1);
        if choice_time > n + 3600000 then raise exception 'wait for the clock'; end if;
        selected := jsonb_set(case when decision->>'side' = 'local' then a else b end,
                              '{overrideAt}', to_jsonb(choice_time));
      elsif coalesce((b->>'overrideAt')::bigint, -1) > coalesce((a->>'overrideAt')::bigint, -1) then
        selected := b;
      end if;
    end if;
    -- Preserve all generated fields from the ordinary winner. Absence of
    -- override with a positive clock is an explicit clear, not a fallback.
    merged := stored.data - 'override' - 'overrideAt';
    if selected->>'override' is not null then merged := merged || jsonb_build_object('override', selected->'override'); end if;
    if selected ? 'overrideAt' then merged := merged || jsonb_build_object('overrideAt', selected->'overrideAt'); end if;
    if merged <> stored.data then
      if octet_length(merged::text) > 100000 then raise exception 'combined plan too large'; end if;
      update public.records r set data = merged, rev = nextval('public.records_rev'), pushed_by = auth.uid()
        where r.space_id = p_space and r.kind = 'setPlans' and r.id = entry.id;
    end if;
  end loop;
  if resolved <> jsonb_array_length(decisions) then
    raise exception 'review changed' using errcode = 'P1112';
  end if;
  exception when sqlstate 'P1111' then
    return query select 'setPlans'::text, pending_review->'local'->>'id', null::jsonb, null::bigint,
                        null::bigint, null::text, pending_review;
    return;
  end;
  return query
    select r.kind, r.id, r.data, r.updated_at, r.rev, null::text, null::jsonb
      from pg_temp.incoming i join public.records r
        on r.space_id = p_space and r.kind = i.kind and r.id = i.id
      where i.refused is null and (r.updated_at <> i.updated_at or r.data <> i.sent)
    union all
    select i.kind, i.id, i.sent, i.updated_at, null::bigint, i.refused, null::jsonb
      from pg_temp.incoming i where i.refused is not null;
end;
$$;
revoke all on function public.push_records(uuid, jsonb, integer, jsonb) from public, anon;
grant execute on function public.push_records(uuid, jsonb, integer, jsonb) to authenticated;
