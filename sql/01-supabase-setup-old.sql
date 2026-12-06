-- Run this once in Supabase: SQL Editor > New query > paste > Run

create table if not exists pp_live (
  id text primary key,
  data jsonb,
  updated_at timestamptz default now()
);

alter table pp_live enable row level security;

create policy "anyone can read" on pp_live for select using (true);
create policy "app can insert" on pp_live for insert with check (true);
create policy "app can update" on pp_live for update using (true);

alter publication supabase_realtime add table pp_live;

insert into pp_live (id, data) values ('main', '{}') on conflict (id) do nothing;
