-- Restore the original achievement reward ranges and introduce score-based,
-- attempt-limited XP for quiz and exam completions.
begin;

-- 1. Restore the original achievement catalogue policy:
-- Easy 50-100, Medium 125-250, Hard 300-500, Legendary 600-1,000 XP.
alter table public.achievement_definitions
  drop constraint if exists achievement_definitions_xp_reward_check;
alter table public.achievement_definitions
  add constraint achievement_definitions_xp_reward_check
  check (xp_reward >= 0 and xp_reward <= 1000);

with ranked as (
  select d.slug, d.difficulty, d.condition_type, d.threshold,
    percent_rank() over (
      partition by d.condition_type, d.difficulty
      order by d.threshold, d.slug
    ) as difficulty_position
  from public.achievement_definitions d
  where d.condition_type <> 'legacy_mastered_topics'
),
rewards as (
  select slug,
    case lower(coalesce(difficulty, 'easy'))
      when 'easy' then 50 + round(difficulty_position * 50)::integer
      when 'medium' then 125 + round(difficulty_position * 125)::integer
      when 'hard' then 300 + round(difficulty_position * 200)::integer
      when 'legendary' then 600 + round(difficulty_position * 400)::integer
      else 50
    end as new_reward
  from ranked
)
update public.achievement_definitions d
set xp_reward = r.new_reward
from rewards r
where d.slug = r.slug
  and d.xp_reward is distinct from r.new_reward;

-- Previously unlocked achievements receive only any unpaid difference.
-- Existing XP is never removed, and this is a single idempotent top-up key.
do $restore_achievement_rewards$
declare
  r record;
  v_paid integer;
  v_delta integer;
begin
  for r in
    select sa.student_id, sa.achievement_slug, d.name, d.xp_reward
    from public.student_achievements sa
    join public.achievement_definitions d on d.slug = sa.achievement_slug
    join public.profiles p on p.id = sa.student_id
    where sa.unlocked_at is not null
      and p.role::text = 'student'
      and p.grade in (9,11)
      and d.condition_type <> 'legacy_mastered_topics'
  loop
    select coalesce(sum(l.xp_awarded),0)::integer into v_paid
    from public.student_xp_ledger l
    where l.student_id = r.student_id
      and l.source_type = 'achievement'
      and l.details->>'achievement_slug' = r.achievement_slug;

    v_delta := greatest(r.xp_reward - v_paid, 0);
    if v_delta > 0 then
      perform public._apply_student_xp(
        r.student_id,
        'achievement',
        r.achievement_slug || ':restore_original_reward:20261109',
        v_delta,
        jsonb_build_object(
          'achievement_slug', r.achievement_slug,
          'achievement_name', r.name,
          'reward_rebalance', true,
          'reward_policy', 'original_50_to_1000',
          'previously_awarded_xp', v_paid,
          'restored_total_achievement_reward', r.xp_reward
        )
      );
    end if;
  end loop;
end;
$restore_achievement_rewards$;

-- 2. Score-based quiz XP. Formula: 10 + (190 * score percentage), rounded.
-- Thus 0% earns 10 XP and 100% earns 200 XP. Each student can earn XP on
-- at most three completed attempts of a given quiz, regardless of creator.
create or replace function public.award_quiz_completion_xp()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $function$
declare
  v_student_id uuid;
  v_quiz_id uuid;
  v_score numeric;
  v_max_score numeric;
  v_base_xp integer;
  v_attempt_count integer;
  v_source_key text;
begin
  if new.completed is not true or old.completed is true then
    return new;
  end if;

  v_student_id := coalesce(new.student_id, new.user_id);
  v_quiz_id := coalesce(new.quiz_id, new.content_id);
  v_score := greatest(coalesce(new.score, 0), 0);
  v_max_score := greatest(coalesce(new.max_score, new.total_questions, 0), 0);

  if v_student_id is null or v_quiz_id is null or v_max_score <= 0 then
    return new;
  end if;

  -- Serialize concurrent completions for this student + quiz.
  perform pg_advisory_xact_lock(
    hashtextextended(v_student_id::text || ':quiz:' || v_quiz_id::text, 0)
  );

  select count(*)::integer into v_attempt_count
  from public.student_xp_ledger l
  where l.student_id = v_student_id
    and l.source_type = 'quiz'
    and (
      l.source_key = v_quiz_id::text
      or l.details->>'quiz_id' = v_quiz_id::text
    );

  if v_attempt_count >= 3 then
    return new;
  end if;

  v_base_xp := least(200, greatest(10,
    10 + round(190 * least(v_score, v_max_score) / v_max_score)::integer
  ));

  -- Preserve the legacy quiz_id key for the first credited attempt.
  -- Later attempts use their immutable attempt UUID.
  v_source_key := case
    when v_attempt_count = 0 then v_quiz_id::text
    else v_quiz_id::text || ':attempt:' || new.id::text
  end;

  perform public._apply_student_xp(
    v_student_id,
    'quiz',
    v_source_key,
    v_base_xp,
    jsonb_build_object(
      'attempt_id', new.id,
      'quiz_id', v_quiz_id,
      'score', v_score,
      'max_score', v_max_score,
      'score_percent', round(100 * least(v_score, v_max_score) / v_max_score, 2),
      'reward_rule', 'score_based_quiz_completion',
      'reward_attempt_number', v_attempt_count + 1,
      'reward_attempt_limit', 3
    )
  );

  return new;
end;
$function$;

-- 3. Score-based exam simulation XP, capped at three rewards for each distinct
-- question-set fingerprint per student. Existing first rewards count toward
-- the cap, preserving the current anti-repeat behavior.
create or replace function public.award_exam_completion_xp()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $function$
declare
  v_fingerprint text;
  v_base_xp integer;
  v_attempt_count integer;
begin
  if new.status <> 'graded' then return new; end if;
  if tg_op = 'UPDATE' and old.status = 'graded' then return new; end if;
  if coalesce(new.max_score, 0) <= 0 then return new; end if;

  select encode(
    extensions.digest(
      string_agg(q.question_id::text, ',' order by q.question_id::text),
      'sha256'
    ),
    'hex'
  )
  into v_fingerprint
  from public.exam_attempt_questions q
  where q.exam_attempt_id = new.id;

  if v_fingerprint is null then return new; end if;

  perform pg_advisory_xact_lock(
    hashtextextended(new.student_id::text || ':exam:' || v_fingerprint, 0)
  );

  select count(*)::integer into v_attempt_count
  from public.student_xp_ledger l
  where l.student_id = new.student_id
    and l.source_type = 'exam'
    and (
      l.source_key = v_fingerprint
      or l.details->>'question_set_fingerprint' = v_fingerprint
    );

  if v_attempt_count >= 3 then return new; end if;

  v_base_xp := least(200, greatest(10,
    10 + round(
      190 * least(greatest(coalesce(new.score,0),0), new.max_score) / new.max_score
    )::integer
  ));

  perform public._apply_student_xp(
    new.student_id,
    'exam',
    case
      when v_attempt_count = 0 then v_fingerprint
      else v_fingerprint || ':attempt:' || new.id::text
    end,
    v_base_xp,
    jsonb_build_object(
      'attempt_id', new.id,
      'question_set_fingerprint', v_fingerprint,
      'score', new.score,
      'max_score', new.max_score,
      'score_percent', round(100 * least(greatest(coalesce(new.score,0),0), new.max_score) / new.max_score, 2),
      'grade', new.grade,
      'reward_rule', 'score_based_exam_completion',
      'reward_attempt_number', v_attempt_count + 1,
      'reward_attempt_limit', 3
    )
  );

  return new;
end;
$function$;

commit;
