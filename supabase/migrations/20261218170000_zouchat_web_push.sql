-- ZouChat : notifications iPhone / navigateur (Web Push). Sans danger si relancé.
create table if not exists public.zouchat_web_push (
  user_id uuid not null references auth.users(id) on delete cascade,
  endpoint text not null check (char_length(endpoint) between 20 and 1000),
  p256dh text not null check (char_length(p256dh) between 20 and 200),
  auth text not null check (char_length(auth) between 10 and 100),
  created_at timestamptz not null default now(),
  primary key (user_id, endpoint)
);
alter table public.zouchat_web_push enable row level security;

drop policy if exists "Own web push select" on public.zouchat_web_push;
create policy "Own web push select" on public.zouchat_web_push for select to authenticated using ((select auth.uid()) = user_id);
drop policy if exists "Own web push insert" on public.zouchat_web_push;
create policy "Own web push insert" on public.zouchat_web_push for insert to authenticated
  with check ((select auth.uid()) = user_id and not public.is_zouchat_banned());
drop policy if exists "Own web push update" on public.zouchat_web_push;
create policy "Own web push update" on public.zouchat_web_push for update to authenticated
  using ((select auth.uid()) = user_id) with check ((select auth.uid()) = user_id);
drop policy if exists "Own web push delete" on public.zouchat_web_push;
create policy "Own web push delete" on public.zouchat_web_push for delete to authenticated using ((select auth.uid()) = user_id);
grant select, insert, update, delete on public.zouchat_web_push to authenticated;
