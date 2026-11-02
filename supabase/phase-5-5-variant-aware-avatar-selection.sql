-- Mr. Matt's eLearning Portal 2.0
-- Phase 5.5: variant-aware avatar selection and starter-skin coverage.
-- Requires Phase 5.4. Preserves existing character/skin ownership and legacy RPC callers.

begin;

-- Every newly introduced character needs a starter skin so an unlocked
-- character can be equipped. Existing starter skins are left untouched.
insert into public.avatar_skins
  (slug,character_slug,name,tier,description,asset_path,unlock_achievement_slug,display_order,is_active)
select c.slug || '_base', c.slug, 'Signature Look', 'base',
       'The character starter outfit.', null, null, 0, true
from public.avatar_characters c
where c.slug in (
  'alchemist','cartographer','botanist','astronomer','engineer','historian',
  'detective','ranger','chronomancer','elementalist','archivist','phoenix_scholar','rkbot'
)
and not exists (
  select 1 from public.avatar_skins s
  where s.character_slug=c.slug and s.tier='base'
)
on conflict (slug) do nothing;

-- Variant-aware RPC. A student can only equip a character and outfit they own,
-- and a live variant that belongs to that same character.
create or replace function public.set_my_avatar(
  p_character_slug text,
  p_skin_slug text,
  p_variant_slug text
)
returns boolean
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid uuid := auth.uid();
begin
  if v_uid is null then raise exception 'Authentication required'; end if;

  if not exists (
    select 1 from public.student_unlocked_characters
    where student_id=v_uid and character_slug=p_character_slug
  ) then
    raise exception 'That character has not been unlocked yet';
  end if;

  if not exists (
    select 1
    from public.student_unlocked_skins us
    join public.avatar_skins s on s.slug=us.skin_slug
    where us.student_id=v_uid
      and us.skin_slug=p_skin_slug
      and s.character_slug=p_character_slug
      and s.is_active=true
  ) then
    raise exception 'That outfit is not unlocked for this character';
  end if;

  if not exists (
    select 1 from public.avatar_character_variants v
    where v.slug=p_variant_slug
      and v.character_slug=p_character_slug
      and v.is_active=true
  ) then
    raise exception 'That character variant is unavailable';
  end if;

  insert into public.student_avatar_profiles
    (student_id,selected_character_slug,selected_skin_slug,selected_variant_slug,updated_at)
  values (v_uid,p_character_slug,p_skin_slug,p_variant_slug,now())
  on conflict (student_id) do update
    set selected_character_slug=excluded.selected_character_slug,
        selected_skin_slug=excluded.selected_skin_slug,
        selected_variant_slug=excluded.selected_variant_slug,
        updated_at=now();

  return true;
end;
$$;

revoke all on function public.set_my_avatar(text,text,text) from public,anon;
grant execute on function public.set_my_avatar(text,text,text) to authenticated;

-- Preserve the original two-argument RPC for older portal versions. It chooses
-- the male variant by default, without invalidating older equipped characters.
create or replace function public.set_my_avatar(
  p_character_slug text,
  p_skin_slug text
)
returns boolean
language plpgsql
security definer
set search_path = public
as $$
declare
  v_variant_slug text;
begin
  select v.slug into v_variant_slug
  from public.avatar_character_variants v
  where v.character_slug=p_character_slug
    and v.is_active=true
  order by case when v.variant_code='male' then 0 else 1 end, v.display_order
  limit 1;

  if v_variant_slug is null then
    raise exception 'No active variant is available for this character';
  end if;

  return public.set_my_avatar(p_character_slug,p_skin_slug,v_variant_slug);
end;
$$;

revoke all on function public.set_my_avatar(text,text) from public,anon;
grant execute on function public.set_my_avatar(text,text) to authenticated;

-- Backfill starter outfits only for students who already own these characters.
insert into public.student_unlocked_skins(student_id,skin_slug,source_achievement_slug)
select uc.student_id,s.slug,uc.source_achievement_slug
from public.student_unlocked_characters uc
join public.avatar_skins s
  on s.character_slug=uc.character_slug and s.tier='base' and s.is_active=true
where uc.character_slug in (
  'alchemist','cartographer','botanist','astronomer','engineer','historian',
  'detective','ranger','chronomancer','elementalist','archivist','phoenix_scholar','rkbot'
)
on conflict (student_id,skin_slug) do nothing;

commit;

-- Verification:
-- select count(*) from public.avatar_character_variants where is_active=true; -- 34
-- select character_slug,count(*) from public.avatar_skins where is_active=true group by character_slug order by character_slug;
-- select proname,pg_get_function_identity_arguments(oid) from pg_proc
-- where pronamespace='public'::regnamespace and proname='set_my_avatar';
