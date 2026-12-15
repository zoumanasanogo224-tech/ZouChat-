-- ZouChat lot 1 : confort de chat (livré/lu, épingler, couper le son, archiver, bloquer,
-- modifier un message, supprimer pour moi, recherche). Sans danger si relancé.
-- À exécuter dans Supabase > SQL Editor APRÈS les scripts précédents (réponses/réactions et statuts).

-- 1. Accusés de réception « livré » (✓✓ gris)
create table if not exists public.message_deliveries (
  message_id uuid not null references public.messages(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  delivered_at timestamptz not null default now(),
  primary key (message_id, user_id)
);
alter table public.message_deliveries enable row level security;
drop policy if exists "deliveries_read" on public.message_deliveries;
create policy "deliveries_read" on public.message_deliveries for select to authenticated
  using (public.can_access_message(message_id));
drop policy if exists "deliveries_insert" on public.message_deliveries;
create policy "deliveries_insert" on public.message_deliveries for insert to authenticated
  with check (user_id = (select auth.uid()) and public.can_access_message(message_id)
    and exists (select 1 from public.messages m where m.id = message_id and m.sender_id <> (select auth.uid())));
grant select, insert on public.message_deliveries to authenticated;
do $$ begin alter publication supabase_realtime add table public.message_deliveries;
exception when duplicate_object then null; when undefined_object then null; end $$;

-- 2. Préférences par discussion : épingler, couper le son, archiver
create table if not exists public.conversation_prefs (
  user_id uuid not null references auth.users(id) on delete cascade,
  conversation_id uuid not null references public.conversations(id) on delete cascade,
  pinned boolean not null default false,
  archived boolean not null default false,
  muted_until timestamptz,
  primary key (user_id, conversation_id)
);
alter table public.conversation_prefs enable row level security;
drop policy if exists "prefs_own" on public.conversation_prefs;
create policy "prefs_own" on public.conversation_prefs for all to authenticated
  using (user_id = (select auth.uid()))
  with check (user_id = (select auth.uid()) and public.is_conversation_member(conversation_id, (select auth.uid())));
grant select, insert, update, delete on public.conversation_prefs to authenticated;

-- 3. Blocage (comme WhatsApp : l'autre ne reçoit plus rien, sans être prévenu)
create table if not exists public.user_blocks (
  blocker_id uuid not null references auth.users(id) on delete cascade,
  blocked_id uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (blocker_id, blocked_id),
  check (blocker_id <> blocked_id)
);
alter table public.user_blocks enable row level security;
drop policy if exists "blocks_own" on public.user_blocks;
create policy "blocks_own" on public.user_blocks for all to authenticated
  using (blocker_id = (select auth.uid())) with check (blocker_id = (select auth.uid()));
grant select, insert, delete on public.user_blocks to authenticated;

create or replace function public.is_hidden_by_block(p_conversation uuid, p_sender uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.user_blocks b where b.blocker_id = (select auth.uid()) and b.blocked_id = p_sender)
     and exists (select 1 from public.conversations c where c.id = p_conversation and not c.is_group)
$$;
revoke execute on function public.is_hidden_by_block(uuid, uuid) from public, anon;
grant execute on function public.is_hidden_by_block(uuid, uuid) to authenticated;
drop policy if exists "Hide messages from blocked users" on public.messages;
create policy "Hide messages from blocked users" on public.messages
  as restrictive for select to authenticated
  using (not public.is_hidden_by_block(conversation_id, sender_id));

-- Un utilisateur bloqué ne voit plus les statuts de celui qui l'a bloqué.
create or replace function public.can_view_status_of(p_owner uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select p_owner = (select auth.uid())
    or (
      exists (
        select 1
        from public.conversation_members a
        join public.conversation_members b on b.conversation_id = a.conversation_id
        join public.conversations c on c.id = a.conversation_id
        where a.user_id = (select auth.uid()) and b.user_id = p_owner and not c.is_group
      )
      and not exists (select 1 from public.zouchat_status_hidden h where h.owner_id = p_owner and h.hidden_user_id = (select auth.uid()))
      and not exists (select 1 from public.user_blocks k where k.blocker_id = p_owner and k.blocked_id = (select auth.uid()))
    )
$$;

-- 4. Modifier un message (texte, 15 minutes)
alter table public.messages add column if not exists edited_at timestamptz;
create or replace function public.edit_message(p_message_id uuid, p_content text)
returns void language plpgsql security definer set search_path = public as $$
declare m public.messages;
begin
  if (select auth.uid()) is null then raise exception 'not authenticated'; end if;
  if public.is_zouchat_banned() then raise exception 'banned'; end if;
  select * into m from public.messages where id = p_message_id;
  if not found or m.sender_id <> (select auth.uid()) then raise exception 'Message introuvable'; end if;
  if now() - m.created_at > interval '15 minutes' then raise exception 'Modification possible pendant 15 minutes seulement'; end if;
  if left(btrim(m.content), 1) = '{' then raise exception 'Seuls les messages texte peuvent être modifiés'; end if;
  if char_length(btrim(coalesce(p_content, ''))) not between 1 and 4000 or left(btrim(p_content), 1) = '{' then raise exception 'Texte invalide'; end if;
  update public.messages set content = btrim(p_content), edited_at = now() where id = p_message_id;
end $$;
revoke all on function public.edit_message(uuid, text) from public, anon;
grant execute on function public.edit_message(uuid, text) to authenticated;

-- 5. Supprimer pour moi seulement
create table if not exists public.message_hidden (
  user_id uuid not null references auth.users(id) on delete cascade,
  message_id uuid not null references public.messages(id) on delete cascade,
  primary key (user_id, message_id)
);
alter table public.message_hidden enable row level security;
drop policy if exists "hidden_own" on public.message_hidden;
create policy "hidden_own" on public.message_hidden for all to authenticated
  using (user_id = (select auth.uid()))
  with check (user_id = (select auth.uid()) and public.can_access_message(message_id));
grant select, insert, delete on public.message_hidden to authenticated;

-- 6. Recherche rapide dans les messages (facultatif : ignoré si l'extension n'existe pas)
do $$ begin
  create extension if not exists pg_trgm;
  create index if not exists messages_content_trgm_idx on public.messages using gin (content gin_trgm_ops);
exception when others then raise notice 'Index de recherche non créé : %', sqlerrm; end $$;
