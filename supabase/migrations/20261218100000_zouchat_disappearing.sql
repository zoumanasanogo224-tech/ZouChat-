-- ZouChat lot 4 : messages éphémères.
-- À exécuter dans Supabase > SQL Editor. Sans danger si relancé.

alter table public.conversations add column if not exists disappear_seconds integer;
alter table public.conversations drop constraint if exists conversations_disappear_values;
alter table public.conversations add constraint conversations_disappear_values
  check (disappear_seconds is null or disappear_seconds in (0, 86400, 604800, 7776000));

alter table public.messages add column if not exists expires_at timestamptz;
create index if not exists messages_expires_idx on public.messages (expires_at) where expires_at is not null;

-- La date d'expiration est toujours calculée par le serveur (impossible à falsifier).
create or replace function public.messages_set_expiry()
returns trigger language plpgsql security definer set search_path = public set row_security = off as $$
declare s integer;
begin
  select c.disappear_seconds into s from public.conversations c where c.id = new.conversation_id;
  if coalesce(s, 0) > 0 then new.expires_at := now() + make_interval(secs => s);
  else new.expires_at := null; end if;
  return new;
end $$;
drop trigger if exists messages_set_expiry on public.messages;
create trigger messages_set_expiry before insert on public.messages
  for each row execute function public.messages_set_expiry();

-- Un message expiré n'est plus lisible par personne.
drop policy if exists "Hide expired messages" on public.messages;
create policy "Hide expired messages" on public.messages
  as restrictive for select to authenticated
  using (expires_at is null or expires_at > now());

-- Activer / changer le minuteur d'une discussion.
create or replace function public.set_disappearing(p_conversation_id uuid, p_seconds integer)
returns void language plpgsql security definer set search_path = public set row_security = off as $$
declare me uuid := auth.uid(); g boolean; only_edit boolean;
begin
  if me is null then raise exception 'Connexion requise'; end if;
  if public.is_zouchat_banned() then raise exception 'Compte suspendu'; end if;
  if p_seconds is null or p_seconds not in (0, 86400, 604800, 7776000) then raise exception 'Durée invalide'; end if;
  select c.is_group, c.group_admins_only_edit into g, only_edit from public.conversations c where c.id = p_conversation_id;
  if not found then raise exception 'Discussion introuvable'; end if;
  if not public.is_conversation_member(p_conversation_id, me) then raise exception 'Tu ne fais pas partie de cette discussion'; end if;
  if g and coalesce(only_edit, false) and not public.is_conversation_admin(p_conversation_id, me) then
    raise exception 'Seuls les administrateurs peuvent modifier ce réglage'; end if;
  update public.conversations set disappear_seconds = nullif(p_seconds, 0) where id = p_conversation_id;
end $$;
revoke all on function public.set_disappearing(uuid, integer) from public, anon;
grant execute on function public.set_disappearing(uuid, integer) to authenticated;

-- Supprime définitivement MES messages expirés ; renvoie les fichiers à effacer du stockage.
create or replace function public.purge_my_expired_messages()
returns text[] language plpgsql security definer set search_path = public set row_security = off as $$
declare me uuid := auth.uid(); r record; paths text[] := '{}'; p text;
begin
  if me is null then return paths; end if;
  for r in select id, content from public.messages
           where sender_id = me and expires_at is not null and expires_at <= now() limit 500 loop
    begin
      p := (r.content::jsonb) ->> 'path';
      if p is not null and left(p, 37) = me::text || '/' then paths := paths || p; end if;
    exception when others then null;
    end;
  end loop;
  delete from public.messages where id in (
    select id from public.messages where sender_id = me and expires_at is not null and expires_at <= now() limit 500);
  return paths;
end $$;
revoke all on function public.purge_my_expired_messages() from public, anon;
grant execute on function public.purge_my_expired_messages() to authenticated;
