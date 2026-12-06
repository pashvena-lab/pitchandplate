-- Pitch & Plate: player stats archive + sponsor reports
-- Run once in Supabase > SQL Editor > New query > Run

-- 1. Every finished match is kept here, so player career stats can be worked out
create table if not exists public.match_archive (
  club_id uuid not null references public.clubs(id) on delete cascade,
  id text not null,
  played_at timestamptz default now(),
  data jsonb not null,
  primary key (club_id, id)
);
alter table public.match_archive enable row level security;
create policy "archive readable by all" on public.match_archive for select using (true);
create policy "owner adds own matches" on public.match_archive for insert to authenticated
  with check (exists (select 1 from public.clubs c where c.id = club_id and c.owner = auth.uid()));
create policy "owner updates own matches" on public.match_archive for update to authenticated
  using (exists (select 1 from public.clubs c where c.id = club_id and c.owner = auth.uid()))
  with check (exists (select 1 from public.clubs c where c.id = club_id and c.owner = auth.uid()));

-- 2. Sponsor views and taps, for each club's sponsor report
create table if not exists public.club_events (
  id bigint generated always as identity primary key,
  club_id uuid not null references public.clubs(id) on delete cascade,
  ref text not null,
  kind text not null,
  at timestamptz default now()
);
create index if not exists club_events_club_at on public.club_events (club_id, at);
alter table public.club_events enable row level security;
-- anyone using the app can record a view or tap (only these kinds, short values)
create policy "anyone records events" on public.club_events for insert to anon, authenticated
  with check (kind in ('view_page','view_card','stream','stream_gfx','tap_web','tap_call','club_wa','club_call','club_page','fee') and length(ref) <= 40);
-- only the club itself can read its numbers
create policy "club reads own events" on public.club_events for select to authenticated
  using (exists (select 1 from public.clubs c where c.id = club_id and c.owner = auth.uid()));
