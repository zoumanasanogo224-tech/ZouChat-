-- ZouChat lot 5 : messages importants (étoile) et sondages.
-- À exécuter dans Supabase > SQL Editor. Sans danger si relancé.

-- ===== Messages importants =====
create table if not exists public.starred_messages (
  user_id uuid not null references auth.users(id) on delete cascade,
  message_id uuid not null references public.messages(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (user_id, message_id)
);
alter table public.starred_messages enable row level security;
drop policy if exists "Own stars select" on public.starred_messages;
create policy "Own stars select" on public.starred_messages for select to authenticated using ((select auth.uid()) = user_id);
drop policy if exists "Own stars insert" on public.starred_messages;
create policy "Own stars insert" on public.starred_messages for insert to authenticated
  with check ((select auth.uid()) = user_id and not public.is_zouchat_banned()
    and exists (select 1 from public.messages m where m.id = message_id));
drop policy if exists "Own stars delete" on public.starred_messages;
create policy "Own stars delete" on public.starred_messages for delete to authenticated using ((select auth.uid()) = user_id);
grant select, insert, delete on public.starred_messages to authenticated;

-- ===== Sondages =====
-- Un sondage est un message dont le contenu est {"type":"poll","q":"…","opts":["…","…"]}.
create or replace function public.poll_vote_allowed(p_message_id uuid, p_index integer)
returns boolean language plpgsql stable security definer set search_path = public set row_security = off as $$
declare conv uuid; c text; n integer;
begin
  select m.conversation_id, m.content into conv, c from public.messages m where m.id = p_message_id;
  if conv is null or not public.is_conversation_member(conv, auth.uid()) then return false; end if;
  begin
    if (c::jsonb) ->> 'type' <> 'poll' then return false; end if;
    n := jsonb_array_length((c::jsonb) -> 'opts');
  exception when others then return false;
  end;
  return p_index >= 0 and p_index < n and n <= 6;
end $$;
revoke all on function public.poll_vote_allowed(uuid, integer) from public, anon;
grant execute on function public.poll_vote_allowed(uuid, integer) to authenticated;

create table if not exists public.poll_votes (
  message_id uuid not null references public.messages(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  option_index smallint not null check (option_index between 0 and 5),
  created_at timestamptz not null default now(),
  primary key (message_id, user_id)
);
alter table public.poll_votes enable row level security;
drop policy if exists "Poll votes select" on public.poll_votes;
create policy "Poll votes select" on public.poll_votes for select to authenticated
  using (exists (select 1 from public.messages m where m.id = message_id));
drop policy if exists "Poll votes insert" on public.poll_votes;
create policy "Poll votes insert" on public.poll_votes for insert to authenticated
  with check ((select auth.uid()) = user_id and not public.is_zouchat_banned() and public.poll_vote_allowed(message_id, option_index::integer));
drop policy if exists "Poll votes update" on public.poll_votes;
create policy "Poll votes update" on public.poll_votes for update to authenticated
  using ((select auth.uid()) = user_id)
  with check ((select auth.uid()) = user_id and not public.is_zouchat_banned() and public.poll_vote_allowed(message_id, option_index::integer));
drop policy if exists "Poll votes delete" on public.poll_votes;
create policy "Poll votes delete" on public.poll_votes for delete to authenticated using ((select auth.uid()) = user_id);
grant select, insert, update, delete on public.poll_votes to authenticated;

-- Résultats en direct.
do $$ begin
  alter publication supabase_realtime add table public.poll_votes;
exception when duplicate_object then null; when undefined_object then null; end $$;
