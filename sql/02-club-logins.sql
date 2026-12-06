-- Pitch & Plate: one login per club
-- Run once in Supabase > SQL Editor > New query > Run

create table if not exists public.clubs (
  id uuid primary key default gen_random_uuid(),
  owner uuid unique references auth.users(id) on delete set null,
  data jsonb not null default '{}'::jsonb,
  updated_at timestamptz default now()
);

create table if not exists public.club_state (
  club_id uuid primary key references public.clubs(id) on delete cascade,
  data jsonb not null default '{}'::jsonb,
  updated_at timestamptz default now()
);

alter table public.clubs enable row level security;
alter table public.club_state enable row level security;

-- Everyone can see clubs, live scores and results
create policy "clubs readable by all" on public.clubs for select using (true);
create policy "state readable by all" on public.club_state for select using (true);

-- A club login can only create/edit its own club
create policy "club owner inserts own club" on public.clubs for insert to authenticated with check (owner = auth.uid());
create policy "club owner updates own club" on public.clubs for update to authenticated using (owner = auth.uid()) with check (owner = auth.uid());

-- A club login can only write its own club's match, results and stream
create policy "owner inserts own state" on public.club_state for insert to authenticated
  with check (exists (select 1 from public.clubs c where c.id = club_id and c.owner = auth.uid()));
create policy "owner updates own state" on public.club_state for update to authenticated
  using (exists (select 1 from public.clubs c where c.id = club_id and c.owner = auth.uid()))
  with check (exists (select 1 from public.clubs c where c.id = club_id and c.owner = auth.uid()));

-- Live updates
alter publication supabase_realtime add table public.clubs;
alter publication supabase_realtime add table public.club_state;

-- Lock the old shared table: nobody can write to it any more
do $$ declare r record; begin
  for r in select policyname from pg_policies where schemaname='public' and tablename='pp_live' and cmd in ('INSERT','UPDATE','ALL','DELETE') loop
    execute format('drop policy %I on public.pp_live', r.policyname);
  end loop;
end $$;
