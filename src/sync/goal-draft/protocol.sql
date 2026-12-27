-- #111 experiment, loaded only into a disposable PGlite by server.ts.
-- This file is not a Supabase migration.
-- Preserve the real RPC's membership, row limits, clock bound, role rules
-- and generated-row winner. Only the new entry point may call the old one.
alter function public.push_records(uuid, jsonb) rename to draft_push_v1;
revoke all on function public.draft_push_v1(uuid, jsonb) from public, anon, authenticated;

create function public.push_records(p_space uuid, p_rows jsonb, p_version integer default null,
                                    p_review jsonb default null)
returns table (kind text, id text, data jsonb, updated_at bigint, rev bigint, refused text)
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
  resolved boolean := false;
begin
  if p_version is distinct from 2 then
    raise exception 'update required before syncing' using errcode = 'P1100';
  end if;
  if public.member_role(p_space) is null then
    raise exception 'not a member of this space' using errcode = '42501';
  end if;
  if jsonb_typeof(p_rows) is distinct from 'array' or jsonb_array_length(p_rows) > 500 then
    raise exception 'invalid batch' using errcode = '22023';
  end if;
  -- The original RPC keeps only one row per id. Two edits for the same
  -- plan in a single push could otherwise bypass manual-choice review.
  if exists (select 1 from jsonb_array_elements(p_rows) e where e->>'kind' = 'setPlans'
             group by e->>'id' having count(*) > 1) then
    raise exception 'duplicate plan' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(p_space::text, 0));
  select jsonb_object_agg(r.id, jsonb_build_object('data', r.data, 'rev', r.rev)) into old_rows
    from public.records r
    where r.space_id = p_space and r.kind = 'setPlans'
    and r.id in (select e->>'id' from jsonb_array_elements(p_rows) e where e->>'kind' = 'setPlans');

  -- The normal row merge and our decision are in this one transaction.
  -- Raising an unresolved review rolls the whole push back.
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
          -- Only the test driver decodes this detail. A real service needs
          -- a typed response and must never write goal values to logs.
          raise exception 'review manual goal' using errcode = 'P1111',
            detail = jsonb_build_object('local', entry.sent, 'remote', b, 'rev', previous->'rev')::text;
        end if;
        if p_review->'local' is distinct from entry.sent or p_review->'remote' is distinct from b
            or p_review->'rev' is distinct from previous->'rev'
            or p_review->>'side' is null or p_review->>'side' not in ('local', 'remote') then
          raise exception 'review changed' using errcode = 'P1112';
        end if;
        resolved := true;
        choice_time := greatest(n, (a->>'overrideAt')::bigint + 1, (b->>'overrideAt')::bigint + 1);
        if choice_time > n + 3600000 then raise exception 'wait for the clock'; end if;
        selected := jsonb_set(case when p_review->>'side' = 'local' then a else b end,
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
  if p_review is not null and not resolved then
    raise exception 'review changed' using errcode = 'P1112';
  end if;
  return query
    select r.kind, r.id, r.data, r.updated_at, r.rev, null::text
      from pg_temp.incoming i join public.records r
        on r.space_id = p_space and r.kind = i.kind and r.id = i.id
      where i.refused is null and (r.updated_at <> i.updated_at or r.data <> i.sent)
    union all
    select i.kind, i.id, i.sent, i.updated_at, null::bigint, i.refused
      from pg_temp.incoming i where i.refused is not null;
end;
$$;
revoke all on function public.push_records(uuid, jsonb, integer, jsonb) from public, anon;
grant execute on function public.push_records(uuid, jsonb, integer, jsonb) to authenticated;
