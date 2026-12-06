-- Give a club its own login (run AFTER creating the user in Authentication > Users,
-- and BEFORE the club logs in for the first time)
-- Change the two values in the 'with' line, then Run.
with pick as (select 'secretary@clontarfcricket.com'::text as email, 'Clontarf Cricket Club'::text as club)
, u as (select id from auth.users where lower(email) = (select lower(email) from pick))
, gone as (delete from public.clubs where owner = (select id from u) and coalesce(data->>'name','') = '' returning 1)
update public.clubs
set owner = (select id from u),
    data = data - 'listed'
where lower(data->>'name') = (select lower(club) from pick)
  and owner is null;
