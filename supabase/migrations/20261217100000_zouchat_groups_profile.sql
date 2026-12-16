-- ZouChat lot 3 : photo de groupe, liens d'invitation, « Infos » du profil.
-- À exécuter dans Supabase > SQL Editor. Sans danger si relancé.

alter table public.conversations add column if not exists avatar_path text;
alter table public.profiles add column if not exists about text;
alter table public.profiles drop constraint if exists profiles_about_len;
alter table public.profiles add constraint profiles_about_len check (about is null or char_length(about) <= 139);

-- Photo de groupe : le fichier est envoyé dans le dossier de l'utilisateur (bucket public zouchat-avatars).
create or replace function public.set_group_avatar(p_conversation_id uuid, p_path text)
returns void language plpgsql security definer set search_path = public set row_security = off as $$
declare me uuid := auth.uid(); only_edit boolean;
begin
  if me is null then raise exception 'Connexion requise'; end if;
  if public.is_zouchat_banned() then raise exception 'Compte suspendu'; end if;
  select c.group_admins_only_edit into only_edit from public.conversations c where c.id = p_conversation_id and c.is_group;
  if not found then raise exception 'Groupe introuvable'; end if;
  if not public.is_conversation_member(p_conversation_id, me) then raise exception 'Tu ne fais pas partie de ce groupe'; end if;
  if coalesce(only_edit, false) and not public.is_conversation_admin(p_conversation_id, me) then
    raise exception 'Seuls les administrateurs peuvent modifier la photo'; end if;
  if p_path is not null and (char_length(p_path) > 200 or left(p_path, 37) <> me::text || '/') then
    raise exception 'Chemin de photo invalide'; end if;
  update public.conversations set avatar_path = p_path where id = p_conversation_id;
end $$;
revoke all on function public.set_group_avatar(uuid, text) from public, anon;
grant execute on function public.set_group_avatar(uuid, text) to authenticated;

-- Liens d'invitation : accès uniquement par les fonctions ci-dessous.
create table if not exists public.group_invites (
  code text primary key,
  conversation_id uuid not null references public.conversations(id) on delete cascade,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  revoked_at timestamptz
);
create unique index if not exists group_invites_active_idx on public.group_invites(conversation_id) where revoked_at is null;
alter table public.group_invites enable row level security;
revoke all on public.group_invites from anon, authenticated;

create or replace function public.get_group_invite(p_conversation_id uuid)
returns text language plpgsql security definer set search_path = public set row_security = off as $$
declare c text;
begin
  if not public.is_conversation_admin(p_conversation_id, auth.uid()) then raise exception 'Réservé aux administrateurs'; end if;
  select code into c from public.group_invites where conversation_id = p_conversation_id and revoked_at is null;
  return c;
end $$;

create or replace function public.create_group_invite(p_conversation_id uuid, p_reset boolean default false)
returns text language plpgsql security definer set search_path = public set row_security = off as $$
declare me uuid := auth.uid(); c text;
begin
  if me is null then raise exception 'Connexion requise'; end if;
  if public.is_zouchat_banned() then raise exception 'Compte suspendu'; end if;
  if not public.is_conversation_admin(p_conversation_id, me) then raise exception 'Réservé aux administrateurs'; end if;
  if not exists (select 1 from public.conversations where id = p_conversation_id and is_group) then raise exception 'Groupe introuvable'; end if;
  select code into c from public.group_invites where conversation_id = p_conversation_id and revoked_at is null;
  if c is not null and not coalesce(p_reset, false) then return c; end if;
  update public.group_invites set revoked_at = now() where conversation_id = p_conversation_id and revoked_at is null;
  c := left(replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', ''), 40);
  insert into public.group_invites(code, conversation_id, created_by) values (c, p_conversation_id, me);
  return c;
end $$;

create or replace function public.revoke_group_invite(p_conversation_id uuid)
returns void language plpgsql security definer set search_path = public set row_security = off as $$
begin
  if not public.is_conversation_admin(p_conversation_id, auth.uid()) then raise exception 'Réservé aux administrateurs'; end if;
  update public.group_invites set revoked_at = now() where conversation_id = p_conversation_id and revoked_at is null;
end $$;

create or replace function public.preview_group_invite(p_code text)
returns table (conversation_id uuid, title text, avatar_path text, member_count integer, already_member boolean)
language plpgsql stable security definer set search_path = public set row_security = off as $$
begin
  if auth.uid() is null then raise exception 'Connexion requise'; end if;
  return query
    select c.id, c.title, c.avatar_path,
           (select count(*)::int from public.conversation_members m where m.conversation_id = c.id),
           exists (select 1 from public.conversation_members m where m.conversation_id = c.id and m.user_id = auth.uid())
    from public.group_invites i join public.conversations c on c.id = i.conversation_id
    where i.code = p_code and i.revoked_at is null and c.is_group;
end $$;

create or replace function public.join_group_by_code(p_code text)
returns uuid language plpgsql security definer set search_path = public set row_security = off as $$
declare me uuid := auth.uid(); cid uuid; n integer;
begin
  if me is null then raise exception 'Connexion requise'; end if;
  if public.is_zouchat_banned() then raise exception 'Compte suspendu'; end if;
  select i.conversation_id into cid from public.group_invites i join public.conversations c on c.id = i.conversation_id
    where i.code = p_code and i.revoked_at is null and c.is_group;
  if cid is null then raise exception 'Lien d’invitation invalide ou expiré'; end if;
  select count(*) into n from public.conversation_members where conversation_id = cid;
  if n >= 256 and not exists (select 1 from public.conversation_members where conversation_id = cid and user_id = me) then
    raise exception 'Ce groupe est complet (256 membres)'; end if;
  insert into public.conversation_members(conversation_id, user_id, role) values (cid, me, 'member') on conflict (conversation_id, user_id) do nothing;
  return cid;
end $$;

do $$ declare f text; begin
  foreach f in array array['get_group_invite(uuid)','create_group_invite(uuid,boolean)','revoke_group_invite(uuid)','preview_group_invite(text)','join_group_by_code(text)'] loop
    execute format('revoke all on function public.%s from public, anon', f);
    execute format('grant execute on function public.%s to authenticated', f);
  end loop;
end $$;
