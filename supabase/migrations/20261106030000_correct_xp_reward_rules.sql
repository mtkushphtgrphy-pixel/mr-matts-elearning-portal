-- XP reward correction: question counters are progress metrics, not XP events.
-- Keep achievements visible/unlockable, but prevent routine question/review counters
-- from generating disproportionate XP. Meaningful milestone achievements retain
-- small difficulty-scaled rewards.
begin;

alter table public.achievement_definitions
  drop constraint if exists achievement_definitions_xp_reward_check;

update public.achievement_definitions
set xp_reward = case
  when condition_type in (
    'chemistry_questions',
    'biology_questions',
    'quiz_questions',
    'quiz_correct',
    'correct_answers',
    'revision_questions'
  ) then 0
  when condition_type = 'mistakes_resolved' then 2
  else case difficulty
    when 'easy' then 5
    when 'medium' then 10
    when 'hard' then 15
    when 'legendary' then 25
    else 5
  end
end;

alter table public.achievement_definitions
  add constraint achievement_definitions_xp_reward_check
  check (xp_reward between 0 and 25);

-- The existing award_achievement_xp trigger remains server-authoritative and
-- awards only on the first unlock transition. Its reset-generation source key
-- plus the ledger's idempotent source key prevent repeat grants.

commit;
