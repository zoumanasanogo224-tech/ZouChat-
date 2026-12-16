-- ZouChat : groupe « ZouChat Général » avec tous les comptes (actuels et futurs).
-- À exécuter dans Supabase > SQL Editor. Sans danger si relancé.
--
-- >>> ÉTAPE OBLIGATOIRE : remplace TON_NOM_UTILISATEUR ci-dessous (ligne « admin_name »)
-- >>> par ton nom d'utilisateur ZouChat, sans le @, par exemple : zouman

create table if not exists public.zouchat_general_group (
  id boolean primary key default true check (id),
  conversation_id uuid not null references public.conversations(id) on delete cascade
);
alter table public.zouchat_general_group enable row level security;
revoke all on public.zouchat_general_group from anon, authenticated;

do $$
declare
  admin_name text := 'TON_NOM_UTILISATEUR';   -- <<< À MODIFIER
  admin_id uuid; conv uuid;
begin
  select p.id into admin_id from public.profiles p where p.username = lower(btrim(regexp_replace(admin_name, '^@', '')));
  if admin_id is null then
    raise exception 'Nom d''utilisateur introuvable : %. Modifie la ligne admin_name puis relance le script.', admin_name;
  end if;

  select g.conversation_id into conv from public.zouchat_general_group g where g.id;
  if conv is null then
    insert into public.conversations(created_by, title, description, is_group)
    values (admin_id, 'ZouChat Général', 'Le groupe de toute la communauté ZouChat. Bienvenue !', true)
    returning id into conv;
    insert into public.zouchat_general_group(id, conversation_id) values (true, conv);
  end if;

  -- Tous les comptes existants deviennent membres.
  insert into public.conversation_members(conversation_id, user_id, role)
  select conv, p.id, 'member' from public.profiles p
  on conflict (conversation_id, user_id) do nothing;

  -- Toi : administrateur.
  insert into public.conversation_members(conversation_id, user_id, role) values (conv, admin_id, 'admin')
  on conflict (conversation_id, user_id) do update set role = 'admin';

  if not exists (select 1 from public.messages m where m.conversation_id = conv) then
    insert into public.messages(conversation_id, sender_id, content)
    values (conv, admin_id, '👋 Bienvenue sur ZouChat ! Ce groupe réunit tous les membres de la communauté.');
  end if;
end $$;

-- Chaque nouveau compte rejoint automatiquement le groupe.
create or replace function public.join_general_group()
returns trigger language plpgsql security definer set search_path = public set row_security = off as $$
declare conv uuid;
begin
  select g.conversation_id into conv from public.zouchat_general_group g where g.id;
  if conv is not null then
    insert into public.conversation_members(conversation_id, user_id, role)
    values (conv, new.id, 'member') on conflict (conversation_id, user_id) do nothing;
  end if;
  return new;
end $$;
revoke all on function public.join_general_group() from public, anon, authenticated;
drop trigger if exists zouchat_join_general on public.profiles;
create trigger zouchat_join_general after insert on public.profiles
  for each row execute function public.join_general_group();
