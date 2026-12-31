-- Does this database keep goals set by hand (docs/adr/0012)? Paste into the Supabase SQL editor
-- after running schema.sql. "Success. No rows returned" means yes. Anything else is an error that
-- says what's wrong. It needs one account, so sign in to the app once first. It syncs two made-up
-- phones in a space of its own and undoes all of it, so nothing is stored and no one's data is
-- read or changed.
do $$
declare
  v_user uuid := (select u.id from auth.users u limit 1);
  v_space uuid;
  v_plan jsonb;
begin
  if v_user is null then
    raise exception 'Nobody has an account here yet, and this needs one to test with. Sign in to the app once, then run this again.';
  end if;
  begin
    insert into public.spaces (name) values ('goal check') returning id into v_space;
    insert into public.space_members (space_id, user_id, role) values (v_space, v_user, 'trainer');
    perform set_config('request.jwt.claim.sub', v_user::text, true);
    -- One phone sets a goal of 80. The other hasn't seen it, and works its own goal out again later.
    perform public.push_records(v_space, '[{"kind": "setPlans", "id": "check", "updated_at": 2000, "data": {"id": "check", "createdAt": 1000, "updatedAt": 2000, "goalWeight": 45, "override": {"weight": 80, "propagate": false}, "overrideAt": 2000}}]');
    perform public.push_records(v_space, '[{"kind": "setPlans", "id": "check", "updated_at": 3000, "data": {"id": "check", "createdAt": 1000, "updatedAt": 3000, "goalWeight": 50}}]');
    select r.data into v_plan from public.records r where r.space_id = v_space;
    raise exception 'undo' using errcode = 'UNDO0';
  exception when sqlstate 'UNDO0' then null;
  end;
  if v_plan->'goalWeight' is distinct from '50' or v_plan->'override'->'weight' is distinct from '80' then
    raise exception 'This database does not keep goals set by hand yet. Run schema.sql, then this again. (It stored %)', v_plan;
  end if;
end $$;
