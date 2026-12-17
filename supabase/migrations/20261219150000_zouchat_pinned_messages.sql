-- ZouChat lot 6 : messages épinglés dans une discussion (3 maximum).
-- À exécuter dans Supabase > SQL Editor. Sans danger si relancé.

create table if not exists public.pinned_messages (
  conversation_id uuid not null references public.conversations(id) on delete cascade,
  message_id uuid not null references public.messages(id) on delete cascade,
  pinned_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  primary key (conversation_id, message_id)
);
alter table public.pinned_messages enable row level security;
revoke all on public.pinned_messages from anon, authenticated;
grant select on public.pinned_messages to authenticated;
drop policy if exists "Members read pins" on public.pinned_messages;
create policy "Members read pins" on public.pinned_messages for select to authenticated
  using (public.is_conversation_member(conversation_id, (select auth.uid())));

create or replace function public.pin_message(p_message_id uuid)
returns void language plpgsql security definer set search_path = public set row_security = off as $$
declare me uuid := auth.uid(); conv uuid; g boolean; only_edit boolean;
begin
  if me is null then raise exception 'Connexion requise'; end if;
  if public.is_zouchat_banned() then raise exception 'Compte suspendu'; end if;
  select m.conversation_id into conv from public.messages m where m.id = p_message_id;
  if conv is null then raise exception 'Message introuvable'; end if;
  if not public.is_conversation_member(conv, me) then raise exception 'Tu ne fais pas partie de cette discussion'; end if;
  select c.is_group, c.group_admins_only_edit into g, only_edit from public.conversations c where c.id = conv;
  if g and coalesce(only_edit, false) and not public.is_conversation_admin(conv, me) then
    raise exception 'Seuls les administrateurs peuvent épingler un message'; end if;
  insert into public.pinned_messages(conversation_id, message_id, pinned_by) values (conv, p_message_id, me)
    on conflict (conversation_id, message_id) do nothing;
  -- 3 messages épinglés au maximum : les plus anciens sont retirés.
  delete from public.pinned_messages p where p.conversation_id = conv and (p.conversation_id, p.message_id) not in (
    select conversation_id, message_id from public.pinned_messages where conversation_id = conv order by created_at desc limit 3);
end $$;
revoke all on function public.pin_message(uuid) from public, anon;
grant execute on function public.pin_message(uuid) to authenticated;

create or replace function public.unpin_message(p_message_id uuid)
returns void language plpgsql security definer set search_path = public set row_security = off as $$
declare me uuid := auth.uid(); conv uuid; g boolean; only_edit boolean;
begin
  if me is null then raise exception 'Connexion requise'; end if;
  select p.conversation_id into conv from public.pinned_messages p where p.message_id = p_message_id;
  if conv is null then return; end if;
  if not public.is_conversation_member(conv, me) then raise exception 'Tu ne fais pas partie de cette discussion'; end if;
  select c.is_group, c.group_admins_only_edit into g, only_edit from public.conversations c where c.id = conv;
  if g and coalesce(only_edit, false) and not public.is_conversation_admin(conv, me) then
    raise exception 'Seuls les administrateurs peuvent désépingler un message'; end if;
  delete from public.pinned_messages where message_id = p_message_id;
end $$;
revoke all on function public.unpin_message(uuid) from public, anon;
grant execute on function public.unpin_message(uuid) to authenticated;

do $$ begin
  alter publication supabase_realtime add table public.pinned_messages;
exception when duplicate_object then null; when undefined_object then null; end $$;
