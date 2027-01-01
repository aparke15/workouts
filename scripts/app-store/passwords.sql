-- Gives App Review's demo accounts new passwords and shows them once. Paste into the Supabase SQL
-- editor, put the four real addresses in the list, and run it. Run it again after each review: the
-- old passwords stop working and the reviewer's sessions end. Steps: docs/app-store/review.md
--
-- It stops, and changes nothing, unless scripts/app-store/fill-demo.ts has filled every account.
-- So a typing mistake can't give somebody else's account a password.
create temp table demo on commit drop as
  select a.email, u.id, encode(extensions.gen_random_bytes(12), 'hex') as password
  from unnest(array[
    'trainer@example.com', 'client@example.com', 'spare-trainer@example.com', 'spare-client@example.com'
  ]) with ordinality as a (email, n)
  left join auth.users u on u.email = lower(a.email)
    and exists (select 1 from public.records r where r.pushed_by = u.id and r.id like 'demo-%')
  order by a.n;

do $$
declare
  v_missing text;
begin
  select string_agg(d.email, ', ') into v_missing from demo d where d.id is null;
  if v_missing is not null then
    raise exception 'Not a filled demo account: %. Run fill-demo.ts first.', v_missing;
  end if;
end $$;

-- Listed first: the server clears the password of any other account.
insert into public.password_accounts (user_id) select d.id from demo d on conflict do nothing;
update auth.users u set encrypted_password = extensions.crypt(d.password, extensions.gen_salt('bf', 10))
  from demo d where u.id = d.id;
delete from auth.sessions s using demo d where s.user_id = d.id;

select d.email, d.password from demo d;
