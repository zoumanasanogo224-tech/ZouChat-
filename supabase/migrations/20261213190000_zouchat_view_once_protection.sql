-- ZouChat : la vue unique est protégée par le serveur.
-- À exécuter après 20261112120000_zouchat_security_hardening.sql.
-- Concerne les nouveaux médias (nom de fichier commençant par « vo_ »).
begin;

create table if not exists public.zouchat_view_once_grants (
  path text primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  expires_at timestamptz not null
);
alter table public.zouchat_view_once_grants enable row level security;
revoke all on public.zouchat_view_once_grants from public, anon, authenticated;

create or replace function public.has_view_once_grant(p_path text)
returns boolean language sql stable security definer set search_path = public as $$
  select exists(
    select 1 from public.zouchat_view_once_grants g
    where g.path = p_path and g.user_id = auth.uid() and g.expires_at > now()
  );
$$;
revoke all on function public.has_view_once_grant(text) from public, anon;
grant execute on function public.has_view_once_grant(text) to authenticated;

create or replace function public.consume_view_once_media(p_message_id uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_message public.messages%rowtype;
  v_payload jsonb;
  v_path text;
begin
  if auth.uid() is null then raise exception 'Authentification requise'; end if;
  if public.is_zouchat_banned() then raise exception 'Compte suspendu'; end if;

  select * into v_message from public.messages where id = p_message_id for update;
  if not found then raise exception 'Message introuvable ou déjà consommé'; end if;
  if v_message.sender_id = auth.uid() then raise exception 'Seul le destinataire peut ouvrir ce média'; end if;
  if not public.is_conversation_member(v_message.conversation_id, auth.uid()) then
    raise exception 'Accès refusé à cette conversation';
  end if;

  begin v_payload := v_message.content::jsonb;
  exception when others then raise exception 'Ce média a déjà été ouvert ou est invalide';
  end;
  v_path := v_payload ->> 'path';
  if coalesce(v_payload ->> 'viewOnce', '') <> 'true'
     or coalesce(v_payload ->> 'type', '') not in ('image', 'video')
     or v_path is null
     or split_part(v_path, '/', 1) <> v_message.sender_id::text
     or split_part(v_path, '/', 2) <> v_message.conversation_id::text then
    raise exception 'Ce média n’est pas disponible en vue unique';
  end if;

  update public.messages set content = '{"type":"view_once_consumed"}' where id = p_message_id;
  insert into public.zouchat_view_once_grants(path, user_id, expires_at)
    values (v_path, auth.uid(), now() + interval '5 minutes')
    on conflict (path) do nothing;

  return jsonb_build_object('path', v_path, 'type', v_payload ->> 'type');
end;
$$;
revoke all on function public.consume_view_once_media(uuid) from public, anon;
grant execute on function public.consume_view_once_media(uuid) to authenticated;

-- Restrictive : s'ajoute aux règles existantes, sans les remplacer.
drop policy if exists "ZouChat view once needs a grant" on storage.objects;
create policy "ZouChat view once needs a grant" on storage.objects
as restrictive for select to authenticated using (
  bucket_id <> 'zouchat-media'
  or left(storage.filename(name), 3) <> 'vo_'
  or (storage.foldername(name))[1] = (select auth.uid())::text
  or public.has_view_once_grant(name)
);

-- L'expéditeur, ou le destinataire qui vient d'ouvrir le média, peut le supprimer.
drop policy if exists "ZouChat media can be deleted" on storage.objects;
create policy "ZouChat media can be deleted" on storage.objects
for delete to authenticated using (
  bucket_id = 'zouchat-media'
  and (
    (storage.foldername(name))[1] = (select auth.uid())::text
    or public.has_view_once_grant(name)
  )
);
commit;
