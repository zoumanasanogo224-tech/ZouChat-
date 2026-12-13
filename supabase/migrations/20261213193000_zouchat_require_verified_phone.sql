-- ZouChat : aucun accès à la messagerie sans numéro de téléphone vérifié.
-- ATTENTION : à exécuter seulement quand l'envoi des SMS fonctionne,
-- et avec l'option « Confirm phone » activée dans Supabase Auth.
begin;

create or replace function public.has_verified_phone()
returns boolean language sql stable security definer set search_path = '' as $$
  select exists(
    select 1 from auth.users u
    where u.id = auth.uid() and u.phone is not null and u.phone_confirmed_at is not null
  );
$$;
revoke all on function public.has_verified_phone() from public, anon;
grant execute on function public.has_verified_phone() to authenticated;

-- Règles restrictives : elles s'ajoutent aux règles existantes.
do $$
declare t text;
begin
  foreach t in array array['messages','conversations','conversation_members','zouchat_statuses','message_read_receipts'] loop
    execute format('drop policy if exists "Verified phone required" on public.%I', t);
    execute format('create policy "Verified phone required" on public.%I as restrictive for all to authenticated using (public.has_verified_phone()) with check (public.has_verified_phone())', t);
  end loop;
end $$;

drop policy if exists "Verified phone required" on public.profiles;
create policy "Verified phone required" on public.profiles
as restrictive for select to authenticated
using (id = (select auth.uid()) or public.has_verified_phone());

drop policy if exists "ZouChat media needs verified phone" on storage.objects;
create policy "ZouChat media needs verified phone" on storage.objects
as restrictive for all to authenticated
using (bucket_id <> 'zouchat-media' or public.has_verified_phone())
with check (bucket_id <> 'zouchat-media' or public.has_verified_phone());

drop policy if exists "ZouChat calls need verified phone" on realtime.messages;
create policy "ZouChat calls need verified phone" on realtime.messages
as restrictive for all to authenticated
using (realtime.topic() not like 'call:%' or public.has_verified_phone())
with check (realtime.topic() not like 'call:%' or public.has_verified_phone());

-- create_dm(), create_group() et add_group_members() contournent les règles ci-dessus.
create or replace function public.require_verified_phone_for_membership()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is not null and not public.has_verified_phone() then
    raise exception 'Vérifie ton numéro de téléphone pour continuer';
  end if;
  return new;
end;
$$;
drop trigger if exists zouchat_membership_verified_phone on public.conversation_members;
create trigger zouchat_membership_verified_phone before insert on public.conversation_members
for each row execute function public.require_verified_phone_for_membership();
commit;
