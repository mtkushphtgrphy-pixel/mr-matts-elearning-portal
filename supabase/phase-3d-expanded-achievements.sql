-- Mr. Matt's eLearning Portal 2.0
-- Phase 3D: expanded achievement catalogue (500+), accurate progress metrics,
-- and a searchable student achievement experience.
-- Requires Phase 1, Phase 2A and Phase 2C migrations.
-- Additive migration: preserves existing achievements, characters and skins.

begin;

-- 12 metric families x 42 milestone tiers = 504 additional achievements.
-- The original Phase 1 achievements remain in the catalogue as well.
with families as (
  select *
  from (values
    ('revision_questions','revision','Questions Practised','Complete','revision questions'),
    ('correct_answers','revision','Correct Answers','Get','correct answers'),
    ('revision_activities','revision','Revision Sessions','Complete','different revision sessions'),
    ('mastered_topics','mastery','Topics Mastered','Master','different topics'),
    ('exam_simulations','exam','Exam Simulations','Complete','exam simulations'),
    ('perfect_exams','exam','Perfect Papers','Earn full marks in','exam simulations'),
    ('biology_questions','revision','Biology Questions','Practise','Grade 9 Biology questions'),
    ('chemistry_questions','revision','Chemistry Questions','Practise','Grade 11 Chemistry questions'),
    ('biology_correct','mastery','Biology Correct Answers','Answer correctly','Grade 9 Biology questions'),
    ('chemistry_correct','mastery','Chemistry Correct Answers','Answer correctly','Grade 11 Chemistry questions'),
    ('learning_days','consistency','Active Learning Days','Study on','different days'),
    ('streak_days','consistency','Learning Streaks','Build a streak of','consecutive days')
  ) as f(metric, category, title, verb, unit)
),
milestones as (
  select f.*, n,
    case when metric in ('revision_questions','correct_answers','biology_questions',
                         'chemistry_questions','biology_correct','chemistry_correct')
      then n * 10 else n end as threshold
  from families f cross join generate_series(1,42) n
)
insert into public.achievement_definitions
  (slug,name,description,category,difficulty,condition_type,threshold,reward_skin_tier,grade_scope)
select
  metric || '_' || lpad(n::text,2,'0'),
  title || ' ' || threshold,
  verb || ' ' || threshold || ' ' || unit || '.',
  category,
  case when n <= 10 then 'easy'
       when n <= 24 then 'medium'
       when n <= 36 then 'hard'
       else 'legendary' end,
  metric,
  threshold,
  null,
  case when metric in ('biology_questions','biology_correct') then '9'
       when metric in ('chemistry_questions','chemistry_correct') then '11'
       else 'shared' end
from milestones
on conflict (slug) do update set
  name=excluded.name,
  description=excluded.description,
  category=excluded.category,
  difficulty=excluded.difficulty,
  condition_type=excluded.condition_type,
  threshold=excluded.threshold,
  grade_scope=excluded.grade_scope;

create index if not exists student_question_result_events_student_metric_idx
  on public.student_question_result_events(student_id, subject, created_at);
create index if not exists exam_attempts_student_metric_idx
  on public.exam_attempts(student_id, status, started_at);

-- Recalculate all achievement progress from trusted server-side records.
-- The question-result event's unique (attempt_id, question_id) key prevents
-- duplicate clicks/retries from inflating counts within one attempt.
create or replace function public.refresh_student_rewards(p_student_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_revision_questions integer := 0;
  v_correct_answers integer := 0;
  v_revision_activities integer := 0;
  v_mastered integer := 0;
  v_exams integer := 0;
  v_perfect integer := 0;
  v_biology_questions integer := 0;
  v_chemistry_questions integer := 0;
  v_biology_correct integer := 0;
  v_chemistry_correct integer := 0;
  v_learning_days integer := 0;
  v_streak_days integer := 0;
  v_metric record;
begin
  if p_student_id is null then return; end if;

  select
    count(*)::integer,
    count(*) filter (where is_correct)::integer,
    count(distinct attempt_id)::integer,
    count(*) filter (where lower(subject) like '%biology%')::integer,
    count(*) filter (where lower(subject) like '%chemistry%')::integer,
    count(*) filter (where is_correct and lower(subject) like '%biology%')::integer,
    count(*) filter (where is_correct and lower(subject) like '%chemistry%')::integer
  into
    v_revision_questions, v_correct_answers, v_revision_activities,
    v_biology_questions, v_chemistry_questions,
    v_biology_correct, v_chemistry_correct
  from public.student_question_result_events
  where student_id = p_student_id;

  select count(*)::integer
  into v_mastered
  from public.student_topic_mastery
  where student_id = p_student_id and mastery_percent >= 80;

  select
    count(*)::integer,
    count(*) filter (where max_score > 0 and score = max_score)::integer
  into v_exams, v_perfect
  from public.exam_attempts
  where student_id = p_student_id and status = 'graded';

  -- Learning days and longest consecutive-day streak are derived from
  -- actual question practice and exam starts, not page visits or client input.
  with activity_dates as (
    select distinct created_at::date as activity_day
    from public.student_question_result_events
    where student_id = p_student_id
    union
    select distinct started_at::date
    from public.exam_attempts
    where student_id = p_student_id
  ),
  numbered as (
    select activity_day,
      activity_day - (row_number() over(order by activity_day))::integer as streak_group
    from activity_dates
  ),
  streak_groups as (
    select streak_group, count(*)::integer as days_in_streak
    from numbered
    group by streak_group
  )
  select
    (select count(*)::integer from activity_dates),
    coalesce((select max(days_in_streak) from streak_groups),0)::integer
  into v_learning_days, v_streak_days;

  for v_metric in
    select d.slug, d.threshold, d.condition_type,
      case d.condition_type
        when 'revision_questions' then v_revision_questions
        when 'revision_activities' then v_revision_activities
        when 'correct_answers' then v_correct_answers
        when 'mastered_topics' then v_mastered
        when 'exam_simulations' then v_exams
        when 'perfect_exams' then v_perfect
        when 'biology_questions' then v_biology_questions
        when 'chemistry_questions' then v_chemistry_questions
        when 'biology_correct' then v_biology_correct
        when 'chemistry_correct' then v_chemistry_correct
        when 'learning_days' then v_learning_days
        when 'streak_days' then v_streak_days
        else 0
      end as current_progress
    from public.achievement_definitions d
  loop
    insert into public.student_achievements
      (student_id, achievement_slug, progress, unlocked_at, updated_at)
    values (
      p_student_id,
      v_metric.slug,
      least(v_metric.current_progress, v_metric.threshold),
      case when v_metric.current_progress >= v_metric.threshold then now() else null end,
      now()
    )
    on conflict (student_id, achievement_slug) do update
      set progress = greatest(public.student_achievements.progress, excluded.progress),
          unlocked_at = coalesce(public.student_achievements.unlocked_at, excluded.unlocked_at),
          updated_at = now();
  end loop;

  -- Preserve the existing character unlock rules.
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

  -- Preserve skin-tier rewards from existing achievement definitions.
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

-- Keep refresh triggers installed by Phase 2C, and make this migration
-- safe to re-run by refreshing every existing student after seeding.
do $$
declare r record;
begin
  for r in select id from public.profiles where role::text = 'student'
  loop
    perform public.refresh_student_rewards(r.id);
  end loop;
end;
$$;

commit;

-- Expected catalogue: at least 515 achievements (504 new + original seeds).
-- New achievements are generated from server-recorded progress and are
-- automatically visible through the existing student catalogue read policy.
