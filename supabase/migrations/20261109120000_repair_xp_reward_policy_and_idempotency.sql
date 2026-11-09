-- Restore the intended small achievement/activity XP policy without touching
-- lifetime XP, spendable XP, existing ledger rows, or historical reward balances.
begin;

-- Keep the current event_reward source and XP-boost implementation intact:
-- this migration deliberately does not replace _apply_student_xp().

-- 1. Question-count milestones are progress-only. Other achievements pay by
-- difficulty within the requested 5-25 XP range.
alter table public.achievement_definitions
  drop constraint if exists achievement_definitions_xp_reward_check;

update public.achievement_definitions
set xp_reward = case
  when condition_type in (
    'biology_questions',
    'chemistry_questions',
    'biology_correct',
    'chemistry_correct',
    'quiz_questions',
    'quiz_correct',
    'correct_answers',
    'revision_questions'
  ) then 0
  else case lower(coalesce(difficulty, 'easy'))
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

-- 2. Give each achievement baseline a stable generation identifier. Fill
-- missing student/achievement baselines without changing existing baselines.
alter table public.student_achievement_reset_baselines
  add column if not exists reset_generation uuid not null default gen_random_uuid();

insert into public.student_achievement_reset_baselines
  (student_id, achievement_slug, baseline_progress, reset_at)
select
  p.id,
  d.slug,
  greatest(coalesce(sa.progress, 0), 0),
  coalesce(
    legacy.legacy_reset_at,
    sa.unlocked_at,
    now()
  )
from public.profiles p
join public.achievement_definitions d
  on d.grade_scope = 'shared' or d.grade_scope = p.grade::text
left join public.student_achievements sa
  on sa.student_id = p.id and sa.achievement_slug = d.slug
left join lateral (
  -- Recover the exact timestamp suffix from the old source key where the
  -- baseline row was missing. This prevents the first repaired unlock from
  -- paying again for an achievement already credited by the old fallback.
  select to_timestamp(
    substring(l.source_key from length(d.slug) + 2),
    'YYYYMMDDHH24MISSUS'
  ) as legacy_reset_at
  from public.student_xp_ledger l
  where l.student_id = p.id
    and l.source_type = 'achievement'
    and left(l.source_key, length(d.slug) + 1) = d.slug || ':'
    and substring(l.source_key from length(d.slug) + 2) ~ '^[0-9]{20}$'
  order by l.created_at desc
  limit 1
) legacy on true
where p.role::text = 'student'
  and p.grade in (9, 11)
on conflict (student_id, achievement_slug) do nothing;

-- Use the stable generation key going forward. The legacy-key guard protects
-- students whose prior award was written while their baseline row was absent.
create or replace function public.award_achievement_xp()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $function$
declare
  v_xp integer;
  v_name text;
  v_reset_at timestamptz;
  v_generation uuid;
  v_legacy_key text;
  v_source_key text;
begin
  if new.unlocked_at is null then return new; end if;
  if tg_op = 'UPDATE' and old.unlocked_at is not null then return new; end if;

  select d.xp_reward, d.name
    into v_xp, v_name
  from public.achievement_definitions d
  where d.slug = new.achievement_slug;

  select b.reset_at, b.reset_generation
    into v_reset_at, v_generation
  from public.student_achievement_reset_baselines b
  where b.student_id = new.student_id
    and b.achievement_slug = new.achievement_slug;

  if not found or v_generation is null then
    raise exception 'Achievement reset baseline missing for student %, achievement %',
      new.student_id, new.achievement_slug;
  end if;

  v_legacy_key := new.achievement_slug || ':' ||
    to_char(v_reset_at, 'YYYYMMDDHH24MISSUS');

  if exists (
    select 1
    from public.student_xp_ledger l
    where l.student_id = new.student_id
      and l.source_type = 'achievement'
      and l.source_key = v_legacy_key
  ) then
    return new;
  end if;

  v_source_key := new.achievement_slug || ':generation:' || v_generation::text;

  if coalesce(v_xp, 0) > 0 then
    perform public._apply_student_xp(
      new.student_id,
      'achievement',
      v_source_key,
      v_xp,
      jsonb_build_object(
        'achievement_slug', new.achievement_slug,
        'achievement_name', v_name,
        'achievement_reset_at', v_reset_at,
        'achievement_reset_generation', v_generation
      )
    );
  end if;

  return new;
end;
$function$;

-- 3. Review resolutions: preserve existing mistake/exam keys and add a
-- separate stable key for flashcard review items.
create or replace function public.award_review_resolution_xp()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $function$
declare
  v_source_key text;
  v_details jsonb;
begin
  if new.understood_at is null then return new; end if;
  if tg_op = 'UPDATE' and old.understood_at is not null then return new; end if;

  if tg_table_name = 'student_flashcard_reviews' then
    v_source_key := 'flashcard-review-resolved:' || new.id::text;
    v_details := jsonb_build_object(
      'flashcard_review_id', new.id,
      'deck_id', new.deck_id,
      'reward_rule', 'review_resolution'
    );
  else
    v_source_key := 'mistake-resolved:' || new.id::text;
    v_details := jsonb_build_object(
      case when tg_table_name = 'student_exam_reviews' then 'exam_review_id' else 'mistake_id' end,
      new.id,
      'reward_rule', 'review_resolution'
    );
  end if;

  perform public._apply_student_xp(
    new.student_id,
    'recovery',
    v_source_key,
    2,
    v_details
  );
  return new;
end;
$function$;

drop trigger if exists trg_award_flashcard_review_resolution_xp
  on public.student_flashcard_reviews;
create trigger trg_award_flashcard_review_resolution_xp
after update of understood_at on public.student_flashcard_reviews
for each row
when (new.understood_at is not null and old.understood_at is null)
execute function public.award_review_resolution_xp();

-- 4. Completion is the reward condition, not a positive score. A valid graded
-- exam with a non-empty question set earns 25 XP once per distinct fingerprint.
create or replace function public.award_exam_completion_xp()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $function$
declare
  v_fingerprint text;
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

  if v_fingerprint is not null then
    perform public._apply_student_xp(
      new.student_id,
      'exam',
      v_fingerprint,
      25,
      jsonb_build_object(
        'attempt_id', new.id,
        'score', new.score,
        'max_score', new.max_score,
        'grade', new.grade,
        'reward_rule', 'exam_completion'
      )
    );
  end if;

  return new;
end;
$function$;

-- Backfill already-resolved flashcard review items that predate the new
-- trigger. The unique ledger key makes this safe to re-run; skip boosts so
-- historical resolutions receive exactly the intended 2 XP.
do $backfill$
declare
  r record;
begin
  for r in
    select fr.student_id, fr.id, fr.deck_id
    from public.student_flashcard_reviews fr
    where fr.understood_at is not null
  loop
    perform public._apply_student_xp(
      r.student_id,
      'recovery',
      'flashcard-review-resolved:' || r.id::text,
      2,
      jsonb_build_object(
        'flashcard_review_id', r.id,
        'deck_id', r.deck_id,
        'reward_rule', 'review_resolution',
        'historical_backfill', true,
        'skip_double_xp', true
      )
    );
  end loop;
end;
$backfill$;

-- 5. Student-facing recent reward wording matches the actual deck-completion
-- trigger; updated in student.html in the same change set.

commit;
