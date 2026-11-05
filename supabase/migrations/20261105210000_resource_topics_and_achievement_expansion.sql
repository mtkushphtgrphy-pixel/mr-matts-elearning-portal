-- Mr. Matt's eLearning Portal
-- Resource-aligned topics and expanded, categorized achievements.
-- Each published teacher-uploaded .pptx is one topic in its own grade.
-- Requires the existing Phase 2.1 XP, Phase 2C avatar, Phase 3D achievement,
-- Phase 3F grade-scope, Phase 3G rank, and full achievement-count migrations.

begin;

select set_config('app.skip_achievement_catalogue_refresh','on',true);

-- Prevent per-row catalogue triggers from refreshing every student during bulk migrations.
-- Normal inserts/updates still perform the original refresh behaviour.
create or replace function public.handle_achievement_catalogue_change()
returns trigger
language plpgsql
security definer
set search_path = public
as $function$
declare
  r record;
begin
  if current_setting('app.skip_achievement_catalogue_refresh', true) = 'on' then
    return new;
  end if;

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
$function$;

-- 1. Achievement categories and explicit, controlled XP rewards.
alter table public.achievement_definitions
  drop constraint if exists achievement_definitions_category_check;
alter table public.achievement_definitions
  add constraint achievement_definitions_category_check
  check (category in (
    'revision','mastery','exam','consistency','collection',
    'quizzes','characters','streaks','xp','flashcards','recovery'
  ));

alter table public.achievement_definitions
  add column if not exists xp_reward integer not null default 5
  check (xp_reward between 0 and 100);

-- Keep old rewards from the former 30/100/300/3000 XP scale under control.
update public.achievement_definitions
set xp_reward = case difficulty
  when 'easy' then 5
  when 'medium' then 10
  when 'hard' then 15
  when 'legendary' then 25
  else 5
end;

-- Retain historical topic progress, but stop treating arbitrary question-topic
-- labels as the official topic catalogue.
update public.achievement_definitions
set name = 'Legacy Topic Milestone ' || threshold,
    condition_type = 'legacy_mastered_topics',
    category = 'collection',
    description = 'Legacy topic milestone retained for historical progress. Current topic mastery is counted from published teacher PowerPoint topics.'
where condition_type = 'mastered_topics';


-- 2. Add 715 repeatable, data-driven achievement milestones.
-- Ten activity families have 65 milestones each. Character milestones are
-- also included as a 65-step collection ladder for future avatar additions.
with families(metric, category, title, verb, unit, multiplier) as (
  values
    ('quiz_questions','quizzes','Quiz Questions Answered','Answer','quiz questions',10),
    ('quiz_completions','quizzes','Unique Quizzes Completed','Complete','different quizzes',1),
    ('quiz_correct','quizzes','Correct Quiz Answers','Get','quiz answers correct',10),
    ('revision_activities','revision','Revision Sessions','Complete','revision sessions',1),
    ('exam_simulations','exam','Exam Simulations','Complete','exam simulations',1),
    ('perfect_exams','exam','Perfect Exam Papers','Earn full marks in','exam simulations',1),
    ('streak_days','streaks','Learning Streaks','Build a streak of','consecutive learning days',1),
    ('xp_total','xp','Lifetime XP Milestones','Earn','total XP',4000),
    ('characters_collected','characters','Avatar Collection','Collect','different characters',1),
    ('flashcards_reviewed','flashcards','Flashcards Reviewed','Review','different flashcards',1),
    ('mistakes_resolved','recovery','Mistakes Mastered','Mark','mistakes as understood',1)
),
milestones as (
  select f.*, n, n * multiplier as target
  from families f
  cross join generate_series(1,65) n
)
insert into public.achievement_definitions
  (slug,name,description,category,difficulty,condition_type,threshold,
   reward_skin_tier,grade_scope,xp_reward)
select
  'next_' || metric || '_' || lpad(n::text,3,'0'),
  title || ' ' || target,
  verb || ' ' || target || ' ' || unit || '.',
  category,
  case when n <= 10 then 'easy'
       when n <= 25 then 'medium'
       when n <= 45 then 'hard'
       else 'legendary' end,
  metric,
  target,
  null,
  'shared',
  case when n <= 10 then 5
       when n <= 25 then 10
       when n <= 45 then 15
       else 25 end
from milestones
on conflict (slug) do update set
  name=excluded.name,
  description=excluded.description,
  category=excluded.category,
  difficulty=excluded.difficulty,
  condition_type=excluded.condition_type,
  threshold=excluded.threshold,
  grade_scope=excluded.grade_scope,
  xp_reward=excluded.xp_reward;

commit;
