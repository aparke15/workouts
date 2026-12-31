-- Read-only preflight for the confirmed project. Inspect PostgreSQL metadata
-- only. No account or workout rows are read, and no app routine is called.
with expected_tables(name, readable) as (
  values ('profiles', false), ('spaces', false), ('space_members', false),
         ('records', true), ('join_attempts', false), ('account_records', true),
         ('body_shares', false), ('library_exercises', false), ('library_admins', false),
         ('departures', false)
), tables as (
  select e.name, e.readable, c.oid, c.relrowsecurity
  from expected_tables e
  left join pg_catalog.pg_class c on c.oid = pg_catalog.to_regclass('public.' || e.name) and c.relkind = 'r'
), expected_api(signature) as (
  values ('is_space_member(uuid)'), ('member_role(uuid)'),
         ('my_account_type()'), ('set_account_type(text)'), ('my_spaces()'),
         ('create_space(text,boolean)'), ('join_space(text)'), ('new_invite_code(uuid)'),
         ('remove_client(uuid)'), ('push_records(uuid,jsonb)'), ('push_account_records(jsonb)'),
         ('my_body_shares()'), ('my_check_in_shares()'), ('set_body_share(uuid,boolean)'),
         ('set_check_in_share(uuid,boolean)'), ('shared_body_entries(uuid)'), ('shared_check_ins(text)'),
         ('depart_space(uuid,text,uuid,uuid)')
), api as (
  select pg_catalog.to_regprocedure('public.' || signature) as oid from expected_api
)
select
  (select bool_and(oid is not null) from tables) as tables_present,
  (select bool_and(relrowsecurity is true) from tables) as rls_enabled,
  pg_catalog.has_schema_privilege('authenticated', 'public', 'USAGE') and
  (select bool_and(oid is not null
    and not pg_catalog.has_table_privilege('anon', oid, 'SELECT,INSERT,UPDATE,DELETE,TRUNCATE')
    and not pg_catalog.has_any_column_privilege('anon', oid, 'SELECT,INSERT,UPDATE')
    and not pg_catalog.has_table_privilege('authenticated', oid, 'INSERT,UPDATE,DELETE,TRUNCATE')
    and not pg_catalog.has_any_column_privilege('authenticated', oid, 'INSERT,UPDATE')
    and pg_catalog.has_any_column_privilege('authenticated', oid, 'SELECT') = readable
    and pg_catalog.has_table_privilege('authenticated', oid, 'SELECT') = readable)
   from tables) as table_grants,
  (select bool_and(
     (select count(*) from pg_catalog.pg_policy p where p.polrelid = t.oid) = 1
     and exists (select 1 from pg_catalog.pg_policy p where p.polrelid = t.oid
       and p.polcmd = 'r' and p.polpermissive and p.polroles = array['authenticated'::regrole::oid]
       and case t.name when 'records' then
         pg_catalog.pg_get_expr(p.polqual, p.polrelid) in ('is_space_member(space_id)', 'public.is_space_member(space_id)')
       else pg_catalog.pg_get_expr(p.polqual, p.polrelid) = '(user_id = auth.uid())' end))
   from tables t where t.readable) as read_policies,
  (select bool_and(oid is not null) from api) as rpc_signatures,
  (select bool_and(oid is not null and pg_catalog.has_function_privilege('authenticated', oid, 'EXECUTE')
    and not pg_catalog.has_function_privilege('anon', oid, 'EXECUTE')) from api) as rpc_grants;
