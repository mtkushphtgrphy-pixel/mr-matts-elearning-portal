-- Mr. Matt's eLearning Portal
-- Resource-aligned topics and expanded, categorized achievements.
-- Each published teacher-uploaded .pptx is one topic in its own grade.
-- Requires the existing Phase 2.1 XP, Phase 2C avatar, Phase 3D achievement,
-- Phase 3F grade-scope, Phase 3G rank, and full achievement-count migrations.

begin;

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

-- Exact XP-rank achievements follow the established portal rank thresholds.
insert into public.achievement_definitions
  (slug,name,description,category,difficulty,condition_type,threshold,
   reward_skin_tier,grade_scope,xp_reward)
values
  ('xp_rank_bronze_7500','Bronze Rank','Reach Bronze rank at 7,500 lifetime XP.','xp','medium','xp_total',7500,null,'shared',10),
  ('xp_rank_silver_25000','Silver Rank','Reach Silver rank at 25,000 lifetime XP.','xp','hard','xp_total',25000,null,'shared',15),
  ('xp_rank_gold_50000','Gold Rank','Reach Gold rank at 50,000 lifetime XP.','xp','hard','xp_total',50000,null,'shared',15),
  ('xp_rank_platinum_80000','Platinum Rank','Reach Platinum rank at 80,000 lifetime XP.','xp','legendary','xp_total',80000,null,'shared',25),
  ('xp_rank_diamond_110000','Diamond Rank','Reach Diamond rank at 110,000 lifetime XP.','xp','legendary','xp_total',110000,null,'shared',25),
  ('xp_rank_elite_150000','Elite Rank','Reach Elite rank at 150,000 lifetime XP.','xp','legendary','xp_total',150000,null,'shared',25),
  ('xp_rank_mythical_240000','Mythical Rank','Reach Mythical rank at 240,000 lifetime XP.','xp','legendary','xp_total',240000,null,'shared',25)
on conflict (slug) do update set
  name=excluded.name,description=excluded.description,category=excluded.category,
  difficulty=excluded.difficulty,condition_type=excluded.condition_type,
  threshold=excluded.threshold,grade_scope=excluded.grade_scope,
  xp_reward=excluded.xp_reward;

-- 3. Create one grade-scoped mastery achievement for every published PPTX.
-- Counts update automatically when a teacher publishes or changes a resource.
create or replace function public.sync_pptx_topic_achievement_definitions(p_grade smallint)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $function$
declare
  v_topic_count integer;
begin
  if p_grade not in (9,11) then return; end if;

  select count(*)::integer into v_topic_count
  from public.resources r
  where r.grade=p_grade
    and r.published is true
    and (
      right(lower(coalesce(r.file_name,'')),5) = '.pptx'
      or right(lower(coalesce(r.file_path,'')),5) = '.pptx'
      or lower(coalesce(r.mime_type,'')) = 'application/vnd.openxmlformats-officedocument.presentationml.presentation'
    );

  insert into public.achievement_definitions
    (slug,name,description,category,difficulty,condition_type,threshold,
     reward_skin_tier,grade_scope,xp_reward)
  select
    'pptx_topics_mastered_g' || p_grade || '_' || lpad(n::text,3,'0'),
    'Master ' || n || ' ' || case when n=1 then 'Topic' else 'Topics' end,
    'Reach at least 80% mastery across five or more practice questions in ' || n || ' different published Grade ' || p_grade || ' PowerPoint topics.',
    'mastery',
    case when n <= 3 then 'easy' when n <= 7 then 'medium' when n <= 15 then 'hard' else 'legendary' end,
    'pptx_topics_mastered',
    n,
    null,
    p_grade::text,
    case when n <= 3 then 10 when n <= 7 then 15 when n <= 15 then 20 else 25 end
  from generate_series(1,v_topic_count) n
  on conflict (slug) do update set
    name=excluded.name,
    description=excluded.description,
    category=excluded.category,
    difficulty=excluded.difficulty,
    condition_type=excluded.condition_type,
    threshold=excluded.threshold,
    grade_scope=excluded.grade_scope,
    xp_reward=excluded.xp_reward;
end;
$function$;

revoke all on function public.sync_pptx_topic_achievement_definitions(smallint) from public,anon,authenticated;


-- Seed the current Grade 9 and Grade 11 PPTX topic catalogues.
select public.sync_pptx_topic_achievement_definitions(9);
select public.sync_pptx_topic_achievement_definitions(11);

commit;
