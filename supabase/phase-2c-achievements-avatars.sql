-- Mr. Matt's eLearning Portal 2.0
-- Phase 2C: achievement awards, character/skin unlocks, and avatar selection.
-- Requires Phase 1, Phase 2A, and Phase 2B migrations.

begin;

insert into public.avatar_skins
  (slug, character_slug, name, tier, description, unlock_achievement_slug, display_order)
select c.slug || '_special', c.slug, 'Mastery Outfit', 'special',
       'A rare outfit awarded for exceptional learning milestones.', null, 5
from public.avatar_characters c
on conflict (slug) do update set
  name = excluded.name, tier = excluded.tier, description = excluded.description,
  is_active = true;

create or replace function public.refresh_student_rewards(p_student_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_revision integer := 0;
  v_mastered integer := 0;
  v_exams integer := 0;
  v_perfect integer := 0;
  v_metric record;
begin
  if p_student_id is null then return; end if;

  select count(*)::integer into v_revision
  from public.student_question_result_events
  where student_id = p_student_id;

  select count(*)::integer into v_mastered
  from public.student_topic_mastery
  where student_id = p_student_id and mastery_percent >= 80;

  select count(*)::integer,
         count(*) filter (where max_score > 0 and score = max_score)::integer
    into v_exams, v_perfect
  from public.exam_attempts
  where student_id = p_student_id and status = 'graded';

  for v_metric in
    select d.slug, d.threshold, d.condition_type,
      case d.condition_type
        when 'revision_activities' then v_revision
        when 'mastered_topics' then v_mastered
        when 'exam_simulations' then v_exams
        when 'perfect_exams' then v_perfect
        else 0
      end as current_progress
    from public.achievement_definitions d
  loop
    insert into public.student_achievements
      (student_id, achievement_slug, progress, unlocked_at, updated_at)
    values (
      p_student_id, v_metric.slug,
      least(v_metric.current_progress, v_metric.threshold),
      case when v_metric.current_progress >= v_metric.threshold then now() else null end,
      now()
    )
    on conflict (student_id, achievement_slug) do update
      set progress = greatest(public.student_achievements.progress, excluded.progress),
          unlocked_at = coalesce(public.student_achievements.unlocked_at, excluded.unlocked_at),
          updated_at = now();
  end loop;

  -- Collection achievements grant their associated characters.
  insert into public.student_unlocked_characters
    (student_id, character_slug, source_achievement_slug)
  select p_student_id, c.slug, c.unlock_achievement_slug
  from public.avatar_characters c
  join public.student_achievements a
    on a.student_id = p_student_id
   and a.achievement_slug = c.unlock_achievement_slug
   and a.unlocked_at is not null
  where c.is_active = true and c.unlock_achievement_slug is not null
  on conflict (student_id, character_slug) do nothing;

  -- Earned revision tiers unlock matching outfits for characters the student owns.
  insert into public.student_unlocked_skins
    (student_id, skin_slug, source_achievement_slug)
  select distinct p_student_id, s.slug, a.achievement_slug
  from public.avatar_skins s
  join public.student_unlocked_characters uc
    on uc.student_id = p_student_id and uc.character_slug = s.character_slug
  join public.student_achievements a
    on a.student_id = p_student_id and a.unlocked_at is not null
  join public.achievement_definitions d on d.slug = a.achievement_slug
  where s.is_active = true and s.tier <> 'base'
    and d.reward_skin_tier = s.tier
  on conflict (student_id, skin_slug) do nothing;
end;
$$;

revoke all on function public.refresh_student_rewards(uuid) from public, anon, authenticated;

create or replace function public.trigger_refresh_student_rewards()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  perform public.refresh_student_rewards(coalesce(new.student_id, old.student_id));
  return new;
end;
$$;

drop trigger if exists refresh_rewards_after_practice_event on public.student_question_result_events;
create trigger refresh_rewards_after_practice_event
after insert or update of is_correct on public.student_question_result_events
for each row execute function public.trigger_refresh_student_rewards();

drop trigger if exists refresh_rewards_after_mastery_update on public.student_topic_mastery;
create trigger refresh_rewards_after_mastery_update
after insert or update of mastery_percent on public.student_topic_mastery
for each row execute function public.trigger_refresh_student_rewards();

drop trigger if exists refresh_rewards_after_exam_grade on public.exam_attempts;
create trigger refresh_rewards_after_exam_grade
after update of status on public.exam_attempts
for each row when (new.status = 'graded' and old.status is distinct from new.status)
execute function public.trigger_refresh_student_rewards();

-- One-time backfill so existing students receive rewards for progress already recorded.
do $$
declare r record;
begin
  for r in select id from public.profiles where role::text = 'student'
  loop
    perform public.refresh_student_rewards(r.id);
  end loop;
end;
$$;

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
  v_uid uuid := auth.uid();
begin
  if v_uid is null then raise exception 'Authentication required'; end if;

  if not exists (
    select 1 from public.student_unlocked_characters
    where student_id = v_uid and character_slug = p_character_slug
  ) then
    raise exception 'That character has not been unlocked yet';
  end if;

  if not exists (
    select 1
    from public.student_unlocked_skins us
    join public.avatar_skins s on s.slug = us.skin_slug
    where us.student_id = v_uid
      and us.skin_slug = p_skin_slug
      and s.character_slug = p_character_slug
      and s.is_active = true
  ) then
    raise exception 'That outfit is not unlocked for this character';
  end if;

  insert into public.student_avatar_profiles
    (student_id, selected_character_slug, selected_skin_slug, updated_at)
  values (v_uid, p_character_slug, p_skin_slug, now())
  on conflict (student_id) do update
    set selected_character_slug = excluded.selected_character_slug,
        selected_skin_slug = excluded.selected_skin_slug,
        updated_at = now();

  return true;
end;
$$;

revoke all on function public.set_my_avatar(text,text) from public, anon;
grant execute on function public.set_my_avatar(text,text) to authenticated;

commit;
