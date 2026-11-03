-- Phase 5.8: learning-first character unlocks; outfit system retired.
-- Requires Phases 5.4 and 5.6. Re-runnable; old outfit rows are retained but disabled.

begin;

alter table public.avatar_characters
  add column if not exists unlock_xp_threshold bigint,
  add column if not exists unlock_achievement_count integer;

-- The Explorer is the only starting character. Eight characters unlock by XP,
-- four by achievement-count milestones, four by specific achievements, and RkBot
-- remains the completion reward for every applicable achievement.
update public.avatar_characters
set is_default=(slug='explorer'),
    unlock_xp_threshold=case slug
      when 'explorer' then 0
      when 'scientist' then 7500
      when 'guardian' then 25000
      when 'enchanter' then 50000
      when 'alchemist' then 80000
      when 'cartographer' then 110000
      when 'botanist' then 150000
      when 'astronomer' then 240000
      else null end,
    unlock_achievement_count=case slug
      when 'engineer' then 100
      when 'historian' then 200
      when 'detective' then 300
      when 'ranger' then 350
      else null end,
    unlock_achievement_slug=case
      when slug in ('chronomancer','elementalist','archivist','phoenix_scholar') then unlock_achievement_slug
      else null end,
    is_active=true
where slug in (
  'explorer','scientist','guardian','enchanter','alchemist','cartographer',
  'botanist','astronomer','engineer','historian','detective','ranger',
  'chronomancer','elementalist','archivist','phoenix_scholar','rkbot'
);

-- Keep a dormant base catalogue row solely to satisfy historical profile foreign keys.
-- No skin is active, displayed, awarded, or selectable in the new portal.
insert into public.avatar_skins
  (slug,character_slug,name,tier,description,asset_path,display_order,is_active)
select c.slug || '_base',c.slug,'Character artwork','base',
       'Retired cosmetic record; character selection is now outfit-free.','',0,false
from public.avatar_characters c
where c.slug in (
  'explorer','scientist','guardian','enchanter','alchemist','cartographer',
  'botanist','astronomer','engineer','historian','detective','ranger',
  'chronomancer','elementalist','archivist','phoenix_scholar','rkbot'
)
on conflict (slug) do update set is_active=false,asset_path='';

update public.avatar_skins set is_active=false;
update public.achievement_definitions set reward_skin_tier=null where reward_skin_tier is not null;
delete from public.student_unlocked_skins;

-- Replace the old 12-character starter grant with Explorer only, then calculate
-- each student's current eligibility under the new ladder.
create or replace function public.refresh_student_avatar_unlocks(p_student_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $phase58$
declare
  v_grade text;
  v_xp bigint := 0;
  v_achievement_count integer := 0;
  v_total_applicable integer := 0;
  v_completed_applicable integer := 0;
begin
  if p_student_id is null then return; end if;

  select p.grade::text into v_grade
  from public.profiles p
  where p.id=p_student_id and p.role::text='student';
  if not found then return; end if;

  select coalesce(x.total_xp,0) into v_xp
  from public.student_xp_accounts x where x.student_id=p_student_id;
  v_xp:=coalesce(v_xp,0);

  select count(*)::integer into v_achievement_count
  from public.achievement_definitions d
  join public.student_achievements a
    on a.student_id=p_student_id and a.achievement_slug=d.slug and a.unlocked_at is not null
  where d.grade_scope='shared' or d.grade_scope=v_grade;

  -- Explorer is the one and only starter character.
  insert into public.student_unlocked_characters(student_id,character_slug,source_achievement_slug)
  values(p_student_id,'explorer',null)
  on conflict(student_id,character_slug) do nothing;

  -- XP ladder.
  insert into public.student_unlocked_characters(student_id,character_slug,source_achievement_slug)
  select p_student_id,c.slug,null
  from public.avatar_characters c
  where c.is_active=true and c.unlock_xp_threshold is not null
    and c.unlock_xp_threshold>0 and v_xp>=c.unlock_xp_threshold
  on conflict(student_id,character_slug) do nothing;

  -- Achievement-count ladder.
  insert into public.student_unlocked_characters(student_id,character_slug,source_achievement_slug)
  select p_student_id,c.slug,null
  from public.avatar_characters c
  where c.is_active=true and c.unlock_achievement_count is not null
    and v_achievement_count>=c.unlock_achievement_count
  on conflict(student_id,character_slug) do nothing;

  -- Specific achievement characters.
  insert into public.student_unlocked_characters(student_id,character_slug,source_achievement_slug)
  select p_student_id,c.slug,c.unlock_achievement_slug
  from public.avatar_characters c
  join public.student_achievements a
    on a.student_id=p_student_id
   and a.achievement_slug=c.unlock_achievement_slug
   and a.unlocked_at is not null
  where c.is_active=true and c.unlock_achievement_slug is not null
  on conflict(student_id,character_slug) do nothing;

  -- RkBot is reserved for completion of all shared + own-grade achievements.
  select count(*)::integer,
         count(*) filter(where a.unlocked_at is not null)::integer
    into v_total_applicable,v_completed_applicable
  from public.achievement_definitions d
  left join public.student_achievements a
    on a.student_id=p_student_id and a.achievement_slug=d.slug
  where d.grade_scope='shared' or d.grade_scope=v_grade;

  if v_total_applicable>0 and v_completed_applicable=v_total_applicable then
    insert into public.student_unlocked_characters(student_id,character_slug,source_achievement_slug)
    select p_student_id,'rkbot',null
    where exists(select 1 from public.avatar_characters where slug='rkbot' and is_active=true)
    on conflict(student_id,character_slug) do nothing;
  end if;

  -- Ensure new students have a saved Explorer profile; do not overwrite a
  -- returning student's manually selected character on later refreshes.
  insert into public.student_avatar_profiles
    (student_id,selected_character_slug,selected_skin_slug,selected_variant_slug,updated_at)
  values(p_student_id,'explorer','explorer_base','explorer_male',now())
  on conflict(student_id) do nothing;
end;
$phase58$;

revoke all on function public.refresh_student_avatar_unlocks(uuid) from public,anon,authenticated;

-- Character-only selection RPC. The selected skin column remains populated with
-- a dormant base reference for compatibility with the legacy profile schema.
create or replace function public.set_my_character(
  p_character_slug text,
  p_variant_slug text
)
returns boolean
language plpgsql
security definer
set search_path = public
as $phase58$
declare
  v_uid uuid:=auth.uid();
begin
  if v_uid is null then raise exception 'Authentication required'; end if;
  if not exists(select 1 from public.student_unlocked_characters
    where student_id=v_uid and character_slug=p_character_slug) then
    raise exception 'That character has not been unlocked yet';
  end if;
  if not exists(select 1 from public.avatar_character_variants
    where slug=p_variant_slug and character_slug=p_character_slug and is_active=true) then
    raise exception 'That character design is unavailable';
  end if;

  insert into public.student_avatar_profiles
    (student_id,selected_character_slug,selected_skin_slug,selected_variant_slug,updated_at)
  values(v_uid,p_character_slug,p_character_slug || '_base',p_variant_slug,now())
  on conflict(student_id) do update set
    selected_character_slug=excluded.selected_character_slug,
    selected_skin_slug=excluded.selected_skin_slug,
    selected_variant_slug=excluded.selected_variant_slug,
    updated_at=now();
  return true;
end;
$phase58$;

revoke all on function public.set_my_character(text,text) from public,anon;
grant execute on function public.set_my_character(text,text) to authenticated;

-- Reset previous broad starter ownership and old outfit selections. Rebuild
-- ownership from current XP/achievement progress without changing XP or scores.
do $phase58do$
declare r record;
begin
  update public.student_avatar_profiles
  set selected_character_slug='explorer',
      selected_skin_slug='explorer_base',
      selected_variant_slug='explorer_male',
      updated_at=now();

  delete from public.student_unlocked_characters;

  for r in select id from public.profiles where role::text='student'
  loop
    perform public.refresh_student_avatar_unlocks(r.id);
  end loop;
end;
$phase58do$;

commit;

-- Verification:
-- select slug,name,unlock_xp_threshold,unlock_achievement_count,unlock_achievement_slug,is_default
-- from public.avatar_characters where is_active=true order by display_order;
-- select student_id,count(*) from public.student_unlocked_characters group by student_id;
-- select count(*) from public.avatar_skins where is_active=true; -- expected 0
