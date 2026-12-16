-- ZouChat lot 2 : historique des appels (onglet « Appels »).
-- À exécuter dans Supabase > SQL Editor APRÈS le script du lot 1. Sans danger si relancé.
create table if not exists public.call_logs (
  id uuid primary key default gen_random_uuid(),
  conversation_id uuid not null references public.conversations(id) on delete cascade,
  caller_id uuid not null references auth.users(id) on delete cascade,
  mode text not null check (mode in ('audio','video')),
  started_at timestamptz not null default now(),
  answered_at timestamptz,
  ended_at timestamptz
);
create index if not exists call_logs_conv_idx on public.call_logs(conversation_id, started_at desc);
alter table public.call_logs enable row level security;

drop policy if exists "call_logs_read" on public.call_logs;
create policy "call_logs_read" on public.call_logs for select to authenticated
  using (public.is_conversation_member(conversation_id, (select auth.uid()))
         and not public.is_hidden_by_block(conversation_id, caller_id));
drop policy if exists "call_logs_insert" on public.call_logs;
create policy "call_logs_insert" on public.call_logs for insert to authenticated
  with check (caller_id = (select auth.uid()) and not public.is_zouchat_banned()
              and public.is_conversation_member(conversation_id, (select auth.uid())));
drop policy if exists "call_logs_update" on public.call_logs;
create policy "call_logs_update" on public.call_logs for update to authenticated
  using (caller_id = (select auth.uid())) with check (caller_id = (select auth.uid()));

revoke all on public.call_logs from anon, authenticated;
grant select, insert on public.call_logs to authenticated;
grant update (answered_at, ended_at) on public.call_logs to authenticated;
