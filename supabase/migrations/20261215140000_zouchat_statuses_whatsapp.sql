-- ZouChat : statuts façon WhatsApp.
--  * texte (fond de couleur), photo ou vidéo, 24 h ;
--  * visibles uniquement par tes contacts (personnes avec qui tu as une discussion privée) ;
--  * liste de contacts à qui tu masques tes statuts ;
--  * liste des personnes qui ont vu chaque statut (visible par le propriétaire seulement).
-- À exécuter une seule fois dans Supabase > SQL Editor. Sans danger si relancé.

alter table public.zouchat_statuses add column if not exists kind text not null default 'text';
alter table public.zouchat_statuses add column if not exists media_path text;
alter table public.zouchat_statuses add column if not exists bg text;
alter table public.zouchat_statuses alter column content set default '';
alter table public.zouchat_statuses drop constraint if exists zouchat_statuses_content_check;
alter table public.zouchat_statuses drop constraint if exists zouchat_statuses_kind_check;
alter table public.zouchat_statuses drop constraint if exists zouchat_statuses_content_len;
alter table public.zouchat_statuses drop constraint if exists zouchat_statuses_shape;
alter table public.zouchat_statuses drop constraint if exists zouchat_statuses_bg_check;
alter table public.zouchat_statuses add constraint zouchat_statuses_kind_check check (kind in ('text','image','video'));
alter table public.zouchat_statuses add constraint zouchat_statuses_content_len check (char_length(content) <= 500);
alter table public.zouchat_statuses add constraint zouchat_statuses_shape check (
  (kind = 'text' and char_length(btrim(content)) > 0 and media_path is null)
  or (kind in ('image','video') and media_path is not null));
alter table public.zouchat_statuses add constraint zouchat_statuses_bg_check check (bg is null or bg ~ '^#[0-9a-fA-F]{6}$');
create index if not exists zouchat_statuses_user_idx on public.zouchat_statuses(user_id, created_at desc);

create table if not exists public.zouchat_status_hidden (
  owner_id uuid not null references auth.users(id) on delete cascade,
  hidden_user_id uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (owner_id, hidden_user_id)
);
alter table public.zouchat_status_hidden enable row level security;
drop policy if exists "status_hidden_own" on public.zouchat_status_hidden;
create policy "status_hidden_own" on public.zouchat_status_hidden for all to authenticated
  using (owner_id = (select auth.uid())) with check (owner_id = (select auth.uid()));
grant select, insert, delete on public.zouchat_status_hidden to authenticated;

-- Peut-on voir les statuts de cette personne ? (soi-même, ou contact en discussion privée, et non masqué)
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
      and not exists (
        select 1 from public.zouchat_status_hidden h
        where h.owner_id = p_owner and h.hidden_user_id = (select auth.uid())
      )
    )
$$;
revoke execute on function public.can_view_status_of(uuid) from public, anon;
grant execute on function public.can_view_status_of(uuid) to authenticated;

drop policy if exists "Authenticated users can read active statuses" on public.zouchat_statuses;
drop policy if exists "Contacts can read active statuses" on public.zouchat_statuses;
create policy "Contacts can read active statuses" on public.zouchat_statuses
  for select to authenticated
  using (user_id = (select auth.uid()) or (expires_at > now() and public.can_view_status_of(user_id)));

drop policy if exists "Users can publish own statuses" on public.zouchat_statuses;
create policy "Users can publish own statuses" on public.zouchat_statuses
  for insert to authenticated
  with check (user_id = (select auth.uid()) and not public.is_zouchat_banned() and expires_at <= now() + interval '24 hours 5 minutes');

create table if not exists public.zouchat_status_views (
  status_id uuid not null references public.zouchat_statuses(id) on delete cascade,
  viewer_id uuid not null references auth.users(id) on delete cascade,
  viewed_at timestamptz not null default now(),
  primary key (status_id, viewer_id)
);
create index if not exists zouchat_status_views_viewer_idx on public.zouchat_status_views(viewer_id);
alter table public.zouchat_status_views enable row level security;
drop policy if exists "status_views_read" on public.zouchat_status_views;
create policy "status_views_read" on public.zouchat_status_views for select to authenticated
  using (viewer_id = (select auth.uid())
    or exists (select 1 from public.zouchat_statuses s where s.id = status_id and s.user_id = (select auth.uid())));
drop policy if exists "status_views_insert" on public.zouchat_status_views;
create policy "status_views_insert" on public.zouchat_status_views for insert to authenticated
  with check (viewer_id = (select auth.uid()) and not public.is_zouchat_banned()
    and exists (select 1 from public.zouchat_statuses s
      where s.id = status_id and s.user_id <> (select auth.uid()) and s.expires_at > now()
        and public.can_view_status_of(s.user_id)));
grant select, insert on public.zouchat_status_views to authenticated;

-- Stockage privé des photos/vidéos de statuts : chemin = <id_auteur>/<fichier>.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('zouchat-status', 'zouchat-status', false, 52428800,
  array['image/jpeg','image/png','image/webp','image/gif','video/mp4','video/webm','video/quicktime'])
on conflict (id) do update set public = false, file_size_limit = 52428800,
  allowed_mime_types = array['image/jpeg','image/png','image/webp','image/gif','video/mp4','video/webm','video/quicktime'];

drop policy if exists "zouchat status upload own" on storage.objects;
create policy "zouchat status upload own" on storage.objects for insert to authenticated
  with check (bucket_id = 'zouchat-status' and (storage.foldername(name))[1] = (select auth.uid())::text and not public.is_zouchat_banned());

drop policy if exists "zouchat status read" on storage.objects;
create policy "zouchat status read" on storage.objects for select to authenticated
  using (bucket_id = 'zouchat-status' and (
    (storage.foldername(name))[1] = (select auth.uid())::text
    or exists (select 1 from public.zouchat_statuses s
      where s.media_path = name and s.expires_at > now() and public.can_view_status_of(s.user_id))));

drop policy if exists "zouchat status delete own" on storage.objects;
create policy "zouchat status delete own" on storage.objects for delete to authenticated
  using (bucket_id = 'zouchat-status' and (storage.foldername(name))[1] = (select auth.uid())::text);
