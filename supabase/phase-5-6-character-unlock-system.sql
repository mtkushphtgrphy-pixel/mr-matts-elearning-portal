-- Mr. Matt's eLearning Portal 2.0
-- Phase 5.6: canonical character unlock rules and dynamic RkBot completion reward.
-- Requires Phases 2C, 3D, 3F, 3G, 5.4 and 5.5.
-- Safe to re-run. Existing character/skin ownership is never deleted or revoked.

begin;

-- 1) Ensure the four approved milestone achievements exist with exact requirements.
-- These use the trusted metric families already calculated by refresh_student_rewards.
insert into public.achievement_definitions
  (slug,name,description,category,difficulty,condition_type,threshold,reward_skin_tier,grade_scope)
values
  ('learning_days_30','Timekeeper','Study on 30 different calendar days to unlock the Chronomancer.','collection','hard','learning_days',30,null,'shared'),
  ('perfect_exams_20','Elemental Mastery','Earn 100% on 20 exam simulations to unlock the Elementalist.','collection','legendary','perfect_exams',20,null,'shared'),
  ('correct_answers_50','Keeper of Knowledge','Answer 500 revision questions correctly to unlock the Archivist.','collection','hard','correct_answers',500,null,'shared'),
  ('streak_days_42','The Undying Flame','Maintain a 42-day consecutive learning streak to unlock the Phoenix Scholar.','collection','legendary','streak_days',42,null,'shared')
on conflict (slug) do update set
  name=excluded.name,
  description=excluded.description,
  category=excluded.category,
  difficulty=excluded.difficulty,
  condition_type=excluded.condition_type,
  threshold=excluded.threshold,
  reward_skin_tier=null,
  grade_scope='shared';

-- 2) Canonical roster rules.
-- The first twelve are always available. The next four are achievement rewards.
-- RkBot has no single achievement slug: it is awarded by the dynamic all-achievements rule.
update public.avatar_characters
set unlock_achievement_slug=null,
    is_default=(slug='explorer'),
    is_active=true
where slug in (
  'explorer','scientist','guardian','enchanter','alchemist','cartographer',
  'botanist','astronomer','engineer','historian','detective','ranger'
);

update public.avatar_characters
set unlock_achievement_slug=case slug
  when 'chronomancer' then 'learning_days_30'
  when 'elementalist' then 'perfect_exams_20'
  when 'archivist' then 'correct_answers_50'
  when 'phoenix_scholar' then 'streak_days_42'
end,
is_default=false,
is_active=true
where slug in ('chronomancer','elementalist','archivist','phoenix_scholar');

update public.avatar_characters
set unlock_achievement_slug=null,is_default=false,is_active=true
where slug='rkbot';

-- Retire two legacy mini-avatars from the visible canonical collection.
-- Their catalogue rows and all student ownership records are deliberately preserved.
update public.avatar_characters
set is_active=false,is_default=false
where slug in ('astronaut','phoenix');

-- 3) Ensure every character has an active starter skin. Existing skin records and
-- unlocks are left untouched; only missing starter rows are created.
insert into public.avatar_skins
  (slug,character_slug,name,tier,description,asset_path,unlock_achievement_slug,display_order,is_active)
select c.slug || '_base',c.slug,'Signature Look','base',
       'The character starter outfit.','',null,0,true
from public.avatar_characters c
where c.slug in (
  'explorer','scientist','guardian','enchanter','alchemist','cartographer',
  'botanist','astronomer','engineer','historian','detective','ranger',
  'chronomancer','elementalist','archivist','phoenix_scholar','rkbot'
)
and not exists (
  select 1 from public.avatar_skins s
  where s.character_slug=c.slug and s.tier='base' and s.is_active=true
)
on conflict (slug) do nothing;

-- Keep XP-rank achievements in sync as well. This version is catalogue-driven,
-- so future xp_total achievements automatically become part of RkBot's requirement.
create or replace function public.sync_student_xp_avatar_rewards(p_student_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $phase56$
declare
  v_xp bigint := 0;
  v_rank record;
begin
  if p_student_id is null then return; end if;

  select coalesce((
    select x.total_xp
    from public.student_xp_accounts x
    where x.student_id=p_student_id
  ),0) into v_xp;

  for v_rank in
    select d.slug,d.threshold
    from public.achievement_definitions d
    where d.condition_type='xp_total'
    order by d.threshold,d.slug
  loop
    insert into public.student_achievements
      (student_id,achievement_slug,progress,unlocked_at,updated_at)
    values (
      p_student_id,v_rank.slug,least(v_xp,v_rank.threshold),
      case when v_xp>=v_rank.threshold then now() else null end,now()
    )
    on conflict (student_id,achievement_slug) do update
      set progress=greatest(public.student_achievements.progress,excluded.progress),
          unlocked_at=coalesce(public.student_achievements.unlocked_at,excluded.unlocked_at),
          updated_at=now();
  end loop;

  -- Award any rank-linked outfit whose achievement has been completed.
  insert into public.student_unlocked_skins
    (student_id,skin_slug,source_achievement_slug)
  select distinct p_student_id,s.slug,d.slug
  from public.avatar_skins s
  join public.student_unlocked_characters uc
    on uc.student_id=p_student_id and uc.character_slug=s.character_slug
  join public.achievement_definitions d
    on d.reward_skin_tier=s.tier and d.condition_type='xp_total'
  join public.student_achievements a
    on a.student_id=p_student_id and a.achievement_slug=d.slug and a.unlocked_at is not null
  where s.is_active=true and s.tier in ('bronze','silver','gold')
  on conflict (student_id,skin_slug) do nothing;
end;
$phase56$;

revoke all on function public.sync_student_xp_avatar_rewards(uuid) from public,anon,authenticated;

create or replace function public.trigger_sync_student_xp_avatar_rewards()
returns trigger
language plpgsql
security definer
set search_path = public
as $phase56$
begin
  perform public.sync_student_xp_avatar_rewards(new.student_id);
  perform public.refresh_student_avatar_unlocks(new.student_id);
  return new;
end;
$phase56$;

revoke all on function public.trigger_sync_student_xp_avatar_rewards() from public,anon,authenticated;
drop trigger if exists trg_sync_student_xp_avatar_rewards on public.student_xp_accounts;
create trigger trg_sync_student_xp_avatar_rewards
after insert or update of total_xp on public.student_xp_accounts
for each row execute function public.trigger_sync_student_xp_avatar_rewards();

-- 4) One trusted grant function handles standard, achievement-based and RkBot unlocks.
create or replace function public.refresh_student_avatar_unlocks(p_student_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_grade text;
  v_total_applicable integer := 0;
  v_completed_applicable integer := 0;
begin
  if p_student_id is null then return; end if;

  select p.grade::text into v_grade
  from public.profiles p
  where p.id=p_student_id and p.role::text='student';

  if not found then return; end if;

  -- The twelve standard characters are granted to every student immediately.
  insert into public.student_unlocked_characters
    (student_id,character_slug,source_achievement_slug)
  select p_student_id,c.slug,null
  from public.avatar_characters c
  where c.is_active=true
    and c.slug in (
      'explorer','scientist','guardian','enchanter','alchemist','cartographer',
      'botanist','astronomer','engineer','historian','detective','ranger'
    )
  on conflict (student_id,character_slug) do nothing;

  -- The four special characters are granted only after their mapped achievement
  -- has been completed. Existing ownership is never removed.
  insert into public.student_unlocked_characters
    (student_id,character_slug,source_achievement_slug)
  select p_student_id,c.slug,c.unlock_achievement_slug
  from public.avatar_characters c
  join public.student_achievements a
    on a.student_id=p_student_id
   and a.achievement_slug=c.unlock_achievement_slug
   and a.unlocked_at is not null
  where c.is_active=true
    and c.slug in ('chronomancer','elementalist','archivist','phoenix_scholar')
    and c.unlock_achievement_slug is not null
  on conflict (student_id,character_slug) do nothing;

  -- RkBot requires every shared achievement plus every achievement scoped to
  -- this student's own grade. Other-grade achievements are excluded.
  -- The query is catalogue-driven, so future achievements automatically count.
  if v_grade is not null then
    select count(*)::integer,
           count(*) filter (where a.unlocked_at is not null)::integer
      into v_total_applicable,v_completed_applicable
    from public.achievement_definitions d
    left join public.student_achievements a
      on a.student_id=p_student_id
     and a.achievement_slug=d.slug
    where d.grade_scope='shared' or d.grade_scope=v_grade;

    if v_total_applicable > 0 and v_completed_applicable=v_total_applicable then
      insert into public.student_unlocked_characters
        (student_id,character_slug,source_achievement_slug)
      select p_student_id,'rkbot',null
      where exists (
        select 1 from public.avatar_characters c
        where c.slug='rkbot' and c.is_active=true
      )
      on conflict (student_id,character_slug) do nothing;
    end if;
  end if;

  -- Ensure every owned canonical character has its starter outfit, including
  -- existing students and characters granted before the base-skin trigger existed.
  insert into public.student_unlocked_skins
    (student_id,skin_slug,source_achievement_slug)
  select uc.student_id,s.slug,uc.source_achievement_slug
  from public.student_unlocked_characters uc
  join public.avatar_skins s
    on s.character_slug=uc.character_slug
   and s.tier='base'
   and s.is_active=true
  where uc.student_id=p_student_id
    and uc.character_slug in (
      'explorer','scientist','guardian','enchanter','alchemist','cartographer',
      'botanist','astronomer','engineer','historian','detective','ranger',
      'chronomancer','elementalist','archivist','phoenix_scholar','rkbot'
    )
  on conflict (student_id,skin_slug) do nothing;
end;
$$;

revoke all on function public.refresh_student_avatar_unlocks(uuid) from public,anon,authenticated;

-- Keep the established Phase 3G base-skin trigger reliable for future character grants.
create or replace function public.grant_character_base_skin()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  insert into public.student_unlocked_skins(student_id,skin_slug,source_achievement_slug)
  select new.student_id,s.slug,new.source_achievement_slug
  from public.avatar_skins s
  where s.character_slug=new.character_slug
    and s.tier='base'
    and s.is_active=true
  on conflict (student_id,skin_slug) do nothing;
  return new;
end;
$$;

revoke all on function public.grant_character_base_skin() from public,anon,authenticated;
drop trigger if exists trg_grant_character_base_skin on public.student_unlocked_characters;
create trigger trg_grant_character_base_skin
after insert on public.student_unlocked_characters
for each row execute function public.grant_character_base_skin();

-- 5) Extend the existing practice/exam reward refresh trigger so avatar grants
-- are recalculated after each trusted progress update (not on every achievement row).
create or replace function public.trigger_refresh_student_rewards()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_student_id uuid;
begin
  if tg_op='DELETE' then
    v_student_id:=old.student_id;
  else
    v_student_id:=new.student_id;
  end if;

  perform public.refresh_student_rewards(v_student_id);
  perform public.refresh_student_avatar_unlocks(v_student_id);

  if tg_op='DELETE' then return old; end if;
  return new;
end;
$$;

revoke all on function public.trigger_refresh_student_rewards() from public,anon,authenticated;

-- 6) New students receive the twelve standard characters as soon as their
-- student profile is created. A later grade assignment also recalculates RkBot eligibility.
create or replace function public.handle_student_avatar_profile_change()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if new.role::text='student' then
    perform public.refresh_student_rewards(new.id);
    perform public.sync_student_xp_avatar_rewards(new.id);
    perform public.refresh_student_avatar_unlocks(new.id);
  end if;
  return new;
end;
$$;

revoke all on function public.handle_student_avatar_profile_change() from public,anon,authenticated;
drop trigger if exists trg_student_avatar_profile_created on public.profiles;
create trigger trg_student_avatar_profile_created
after insert or update of role,grade on public.profiles
for each row
when (new.role::text='student')
execute function public.handle_student_avatar_profile_change();

-- 7) When a new achievement is added or its grade/metric definition changes,
-- recalculate each student's achievement progress and RkBot eligibility.
create or replace function public.handle_achievement_catalogue_change()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  r record;
begin
  for r in
    select p.id
    from public.profiles p
    where p.role::text='student'
  loop
    perform public.refresh_student_rewards(r.id);
    perform public.sync_student_xp_avatar_rewards(r.id);
    perform public.refresh_student_avatar_unlocks(r.id);
  end loop;
  return new;
end;
$$;

revoke all on function public.handle_achievement_catalogue_change() from public,anon,authenticated;
drop trigger if exists trg_refresh_rewards_after_achievement_catalogue_change on public.achievement_definitions;
create trigger trg_refresh_rewards_after_achievement_catalogue_change
after insert or update of grade_scope,condition_type,threshold
on public.achievement_definitions
for each row execute function public.handle_achievement_catalogue_change();

-- 8) Backfill all existing students without removing any previous unlocks.
do $phase56do$
declare r record;
begin
  for r in
    select p.id
    from public.profiles p
    where p.role::text='student'
  loop
    perform public.refresh_student_rewards(r.id);
    perform public.sync_student_xp_avatar_rewards(r.id);
    perform public.refresh_student_avatar_unlocks(r.id);
  end loop;
end;
$phase56do$;

commit;

-- Verification queries:
-- 1) Canonical active roster should contain 17 characters:
-- select slug,name,unlock_achievement_slug,is_default
-- from public.avatar_characters where is_active=true order by display_order;
--
-- 2) Each student should own the 12 standard characters:
-- select student_id,count(*) filter (where character_slug in
-- ('explorer','scientist','guardian','enchanter','alchemist','cartographer',
--  'botanist','astronomer','engineer','historian','detective','ranger')) as standard_owned
-- from public.student_unlocked_characters group by student_id;
--
-- 3) Unlock milestones:
-- select slug,name,condition_type,threshold,grade_scope
-- from public.achievement_definitions
-- where slug in ('learning_days_30','perfect_exams_20','correct_answers_50','streak_days_42');
--
-- 4) RkBot is awarded only when every shared + own-grade achievement is unlocked.
