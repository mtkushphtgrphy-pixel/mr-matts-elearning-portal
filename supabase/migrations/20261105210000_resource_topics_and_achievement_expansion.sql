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

commit;
