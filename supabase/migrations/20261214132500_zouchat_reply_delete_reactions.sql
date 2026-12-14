-- ZouChat : répondre, supprimer pour tous et réactions.
-- Peut être relancé sans risque. Aucun message existant n'est modifié.
begin;

alter table public.messages
  add column if not exists reply_to uuid references public.messages(id) on delete set null;

create or replace function public.zouchat_check_reply()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.reply_to is not null and not exists(
    select 1 from public.messages m where m.id = new.reply_to and m.conversation_id = new.conversation_id
  ) then
    raise exception 'La réponse doit concerner un message de la même discussion';
  end if;
  return new;
end;
$$;
drop trigger if exists zouchat_check_reply on public.messages;
create trigger zouchat_check_reply before insert on public.messages
for each row execute function public.zouchat_check_reply();

create table if not exists public.message_reactions (
  message_id uuid not null references public.messages(id) on delete cascade,
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  emoji text not null check (emoji in ('👍','❤️','😂','😮','😢','🙏')),
  primary key (message_id, user_id)
);
alter table public.message_reactions enable row level security;
revoke all on public.message_reactions from anon;
grant select, insert, update, delete on public.message_reactions to authenticated;

create or replace function public.can_access_message(p_message_id uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists(
    select 1 from public.messages m
    where m.id = p_message_id and public.is_conversation_member(m.conversation_id, auth.uid())
  );
$$;
revoke all on function public.can_access_message(uuid) from public, anon;
grant execute on function public.can_access_message(uuid) to authenticated;

drop policy if exists "Members read reactions" on public.message_reactions;
create policy "Members read reactions" on public.message_reactions
for select to authenticated using (public.can_access_message(message_id));
drop policy if exists "Members add own reaction" on public.message_reactions;
create policy "Members add own reaction" on public.message_reactions
for insert to authenticated with check (
  user_id = auth.uid() and public.can_access_message(message_id) and not public.is_zouchat_banned());
drop policy if exists "Members change own reaction" on public.message_reactions;
create policy "Members change own reaction" on public.message_reactions
for update to authenticated using (user_id = auth.uid()) with check (
  user_id = auth.uid() and public.can_access_message(message_id) and not public.is_zouchat_banned());
drop policy if exists "Members remove own reaction" on public.message_reactions;
create policy "Members remove own reaction" on public.message_reactions
for delete to authenticated using (user_id = auth.uid());

-- Seul l'expéditeur peut supprimer. Renvoie le chemin du média à effacer, s'il y en a un.
create or replace function public.delete_message(p_message_id uuid)
returns text language plpgsql security definer set search_path = public as $$
declare
  v_message public.messages%rowtype;
  v_path text;
begin
  if auth.uid() is null then raise exception 'Authentification requise'; end if;
  if public.is_zouchat_banned() then raise exception 'Compte suspendu'; end if;
  select * into v_message from public.messages where id = p_message_id for update;
  if not found or v_message.sender_id <> auth.uid()
     or not public.is_conversation_member(v_message.conversation_id, auth.uid()) then
    raise exception 'Tu ne peux supprimer que tes propres messages';
  end if;
  begin v_path := v_message.content::jsonb ->> 'path';
  exception when others then v_path := null;
  end;
  if v_path is not null and split_part(v_path, '/', 1) <> auth.uid()::text then v_path := null; end if;
  update public.messages set content = '{"type":"deleted"}' where id = p_message_id;
  delete from public.message_reactions where message_id = p_message_id;
  return v_path;
end;
$$;
revoke all on function public.delete_message(uuid) from public, anon;
grant execute on function public.delete_message(uuid) to authenticated;

do $$ begin
  if exists(select 1 from pg_publication where pubname = 'supabase_realtime')
     and not exists(select 1 from pg_publication_tables where pubname = 'supabase_realtime'
                    and schemaname = 'public' and tablename = 'message_reactions') then
    alter publication supabase_realtime add table public.message_reactions;
  end if;
end $$;
commit;
