-- Mr. Matt's eLearning Portal 2.0
-- Phase 2.1: server-authoritative XP ledger and secure award functions.
-- Additive migration. Requires:
--   student-revision-foundation.sql
--   phase-2-practice-rpcs.sql
--   phase-2b-exam-simulations.sql
--   phase-2h-student-flashcards.sql
-- Run in Supabase SQL Editor as the project owner.

begin;

-- ---------------------------------------------------------------------
-- 1. XP account + immutable ledger
-- ---------------------------------------------------------------------
create table if not exists public.student_xp_accounts (
  student_id uuid primary key references public.profiles(id) on delete cascade,
  total_xp bigint not null default 0 check (total_xp >= 0),
  updated_at timestamptz not null default now()
);

create table if not exists public.student_xp_ledger (
  id uuid primary key default gen_random_uuid(),
  student_id uuid not null references public.profiles(id) on delete cascade,
  source_type text not null check (
    source_type in ('quiz', 'exam', 'flashcard', 'achievement', 'customization', 'teacher_adjustment')
  ),
  source_key text not null,
  xp_awarded integer not null check (xp_awarded > 0),
  details jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  unique (student_id, source_type, source_key)
);

create index if not exists student_xp_ledger_student_recent_idx
  on public.student_xp_ledger (student_id, created_at desc);

alter table public.student_xp_accounts enable row level security;
alter table public.student_xp_ledger enable row level security;

revoke all on public.student_xp_accounts, public.student_xp_ledger from anon, authenticated;
grant select on public.student_xp_accounts, public.student_xp_ledger to authenticated;

drop policy if exists "Students read own XP account" on public.student_xp_accounts;
create policy "Students read own XP account"
on public.student_xp_accounts for select to authenticated
using (student_id = auth.uid());

drop policy if exists "Students read own XP ledger" on public.student_xp_ledger;
create policy "Students read own XP ledger"
on public.student_xp_ledger for select to authenticated
using (student_id = auth.uid());

insert into public.student_xp_accounts (student_id)
select id from public.profiles where role::text = 'student'
on conflict (student_id) do nothing;

-- ---------------------------------------------------------------------
-- 2. Private atomic ledger writer. No browser role can execute this.
-- The unique source key makes every award idempotent.
-- ---------------------------------------------------------------------
create or replace function public._apply_student_xp(
  p_student_id uuid,
  p_source_type text,
  p_source_key text,
  p_xp integer,
  p_details jsonb default '{}'::jsonb
)
returns boolean
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_inserted integer;
begin
  if p_student_id is null or p_source_key is null or length(trim(p_source_key)) = 0 then
    raise exception 'A student and unique XP source are required';
  end if;
  if p_xp is null or p_xp <= 0 then return false; end if;
  if p_source_type not in ('quiz','exam','flashcard','achievement','customization','teacher_adjustment') then
    raise exception 'Unsupported XP source';
  end if;
  if not exists (
    select 1 from public.profiles p
    where p.id = p_student_id and p.role::text = 'student' and p.grade in (9,11)
  ) then
    raise exception 'Eligible student profile not found';
  end if;

  insert into public.student_xp_accounts (student_id)
  values (p_student_id)
  on conflict (student_id) do nothing;

  insert into public.student_xp_ledger
    (student_id, source_type, source_key, xp_awarded, details)
  values
    (p_student_id, p_source_type, p_source_key, p_xp, coalesce(p_details, '{}'::jsonb))
  on conflict (student_id, source_type, source_key) do nothing;

  get diagnostics v_inserted = row_count;
  if v_inserted = 0 then return false; end if;

  update public.student_xp_accounts
  set total_xp = total_xp + p_xp, updated_at = now()
  where student_id = p_student_id;

  return true;
end;
$$;

revoke all on function public._apply_student_xp(uuid,text,text,integer,jsonb) from public, anon, authenticated;

-- ---------------------------------------------------------------------
-- 3. Quiz XP: up to 25, based on server-recorded answer events.
-- One award per student per quiz, even if they repeat the quiz attempt.
-- The client-provided score is deliberately NOT trusted.
-- ---------------------------------------------------------------------
create or replace function public.award_quiz_completion_xp()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_total integer;
  v_correct integer;
  v_xp integer;
begin
  if new.completed is not true or old.completed is true then return new; end if;

  select count(*), count(*) filter (where e.is_correct)
  into v_total, v_correct
  from public.student_question_result_events e
  where e.attempt_id = new.id
    and e.student_id = new.user_id
    and e.quiz_id = new.quiz_id;

  if v_total < 1 then return new; end if;

  v_xp := floor(25.0 * v_correct / v_total)::integer;
  if v_xp > 0 then
    perform public._apply_student_xp(
      new.user_id, 'quiz', new.quiz_id::text, v_xp,
      jsonb_build_object('attempt_id',new.id,'questions_answered',v_total,'correct',v_correct)
    );
  end if;
  return new;
end;
$$;

drop trigger if exists trg_award_quiz_completion_xp on public.quiz_attempts;
create trigger trg_award_quiz_completion_xp
after update of completed on public.quiz_attempts
for each row
when (new.completed is true and old.completed is distinct from true)
execute function public.award_quiz_completion_xp();

revoke all on function public.award_quiz_completion_xp() from public, anon, authenticated;

-- ---------------------------------------------------------------------
-- 4. Exam XP: up to 200, calculated from the server-graded result.
-- A content fingerprint prevents replaying the same frozen question set
-- in a fresh attempt to farm XP. Different exam question sets can earn XP.
-- ---------------------------------------------------------------------
create or replace function public.award_exam_completion_xp()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_fingerprint text;
  v_xp integer;
begin
  if new.status <> 'graded' or old.status = 'graded' then return new; end if;
  if coalesce(new.max_score,0) <= 0 or coalesce(new.score,0) <= 0 then return new; end if;

  select encode(digest(string_agg(q.question_id::text, ',' order by q.question_id::text), 'sha256'),'hex')
  into v_fingerprint
  from public.exam_attempt_questions q
  where q.exam_attempt_id = new.id;

  if v_fingerprint is null then return new; end if;

  v_xp := least(200, greatest(0, round(200.0 * new.score / new.max_score)::integer));
  if v_xp > 0 then
    perform public._apply_student_xp(
      new.student_id, 'exam', v_fingerprint, v_xp,
      jsonb_build_object('attempt_id',new.id,'score',new.score,'max_score',new.max_score,'grade',new.grade)
    );
  end if;
  return new;
end;
$$;

drop trigger if exists trg_award_exam_completion_xp on public.exam_attempts;
create trigger trg_award_exam_completion_xp
after update of status on public.exam_attempts
for each row
when (new.status = 'graded' and old.status is distinct from 'graded')
execute function public.award_exam_completion_xp();

revoke all on function public.award_exam_completion_xp() from public, anon, authenticated;

-- ---------------------------------------------------------------------
-- 5. Achievement XP: difficulty-controlled reward, never client supplied.
-- easy=30, medium=100, hard=300, legendary=3000.
-- ---------------------------------------------------------------------
create or replace function public.award_achievement_xp()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_difficulty text;
  v_xp integer;
begin
  if new.unlocked_at is null or old.unlocked_at is not null then return new; end if;

  select d.difficulty into v_difficulty
  from public.achievement_definitions d
  where d.slug = new.achievement_slug;

  v_xp := case v_difficulty
    when 'easy' then 30
    when 'medium' then 100
    when 'hard' then 300
    when 'legendary' then 3000
    else 0
  end;

  if v_xp > 0 then
    perform public._apply_student_xp(
      new.student_id, 'achievement', new.achievement_slug, v_xp,
      jsonb_build_object('achievement_slug',new.achievement_slug,'difficulty',v_difficulty)
    );
  end if;
  return new;
end;
$$;

drop trigger if exists trg_award_achievement_xp on public.student_achievements;
create trigger trg_award_achievement_xp
after insert or update of unlocked_at on public.student_achievements
for each row
when (new.unlocked_at is not null)
execute function public.award_achievement_xp();

revoke all on function public.award_achievement_xp() from public, anon, authenticated;

-- ---------------------------------------------------------------------
-- 6. Customization XP: one-time 100 XP, only after an actual selection
-- change from the student's current character/skin.
-- ---------------------------------------------------------------------
create or replace function public.award_first_customization_xp()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if new.selected_character_slug is distinct from old.selected_character_slug
     or new.selected_skin_slug is distinct from old.selected_skin_slug then
    perform public._apply_student_xp(
      new.student_id, 'customization', 'first-customization', 100,
      jsonb_build_object('character',new.selected_character_slug,'skin',new.selected_skin_slug)
    );
  end if;
  return new;
end;
$$;

drop trigger if exists trg_award_first_customization_xp on public.student_avatar_profiles;
create trigger trg_award_first_customization_xp
after update of selected_character_slug, selected_skin_slug on public.student_avatar_profiles
for each row
when (
  new.selected_character_slug is distinct from old.selected_character_slug
  or new.selected_skin_slug is distinct from old.selected_skin_slug
)
execute function public.award_first_customization_xp();

revoke all on function public.award_first_customization_xp() from public, anon, authenticated;

-- ---------------------------------------------------------------------
-- 7. Flashcard XP: one point per distinct card actually opened/reviewed,
-- capped at 50 XP per deck. The RPC validates deck ownership and card
-- membership; the student cannot submit an XP amount.
-- ---------------------------------------------------------------------
create table if not exists public.student_flashcard_xp_events (
  id uuid primary key default gen_random_uuid(),
  student_id uuid not null references public.profiles(id) on delete cascade,
  deck_id uuid not null references public.student_flashcard_decks(id) on delete cascade,
  card_fingerprint text not null,
  created_at timestamptz not null default now(),
  unique (student_id, deck_id, card_fingerprint)
);

alter table public.student_flashcard_xp_events enable row level security;
revoke all on public.student_flashcard_xp_events from anon, authenticated;

create or replace function public.record_flashcard_xp_event(
  p_deck_id uuid,
  p_card_front text
)
returns integer
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
  v_cards jsonb;
  v_front text := left(trim(coalesce(p_card_front,'')),4000);
  v_fingerprint text;
  v_inserted integer;
  v_count integer;
begin
  if v_uid is null then raise exception 'Authentication required'; end if;
  if v_front = '' then raise exception 'Flashcard content is required'; end if;

  select d.cards into v_cards
  from public.student_flashcard_decks d
  join public.profiles p on p.id = d.student_id
  where d.id = p_deck_id
    and d.student_id = v_uid
    and p.role::text = 'student'
    and p.grade = d.grade
  for update of d;

  if v_cards is null then raise exception 'Flashcard deck not found'; end if;

  if not exists (
    select 1
    from jsonb_array_elements(v_cards) card
    where coalesce(card->>'front', card->>'question', card->>'term') = v_front
  ) then
    raise exception 'That card is not part of this deck';
  end if;

  v_fingerprint := encode(digest(lower(trim(v_front)),'sha256'),'hex');

  insert into public.student_flashcard_xp_events (student_id,deck_id,card_fingerprint)
  values (v_uid,p_deck_id,v_fingerprint)
  on conflict (student_id,deck_id,card_fingerprint) do nothing;

  get diagnostics v_inserted = row_count;
  if v_inserted = 0 then return 0; end if;

  select count(*) into v_count
  from public.student_flashcard_xp_events
  where student_id = v_uid and deck_id = p_deck_id;

  if v_count > 50 then return 0; end if;

  perform public._apply_student_xp(
    v_uid, 'flashcard', p_deck_id::text || ':' || v_fingerprint, 1,
    jsonb_build_object('deck_id',p_deck_id)
  );
  return 1;
end;
$$;

revoke all on function public.record_flashcard_xp_event(uuid,text) from public, anon;
grant execute on function public.record_flashcard_xp_event(uuid,text) to authenticated;

-- ---------------------------------------------------------------------
-- 8. Student-safe XP summary. No rank thresholds or formulas are exposed.
-- ---------------------------------------------------------------------
create or replace function public.get_my_xp_summary()
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
  v_total bigint;
  v_recent jsonb;
begin
  if v_uid is null then raise exception 'Authentication required'; end if;
  if not exists (
    select 1 from public.profiles
    where id = v_uid and role::text = 'student' and grade in (9,11)
  ) then
    raise exception 'Student access required';
  end if;

  select coalesce(a.total_xp,0) into v_total
  from public.student_xp_accounts a where a.student_id = v_uid;

  select coalesce(jsonb_agg(jsonb_build_object(
    'source_type',l.source_type,
    'xp_awarded',l.xp_awarded,
    'created_at',l.created_at
  ) order by l.created_at desc),'[]'::jsonb)
  into v_recent
  from (
    select * from public.student_xp_ledger
    where student_id = v_uid
    order by created_at desc
    limit 10
  ) l;

  return jsonb_build_object('total_xp',coalesce(v_total,0),'recent_awards',v_recent);
end;
$$;

revoke all on function public.get_my_xp_summary() from public, anon;
grant execute on function public.get_my_xp_summary() to authenticated;

commit;

-- Notes:
-- * XP is awarded by database triggers or the ownership-checked flashcard RPC.
-- * No client-callable function accepts an XP amount or another student's ID.
-- * Quiz score is derived from server-recorded question result events, not
--   quiz_attempts.score/max_score supplied by the browser.
-- * Exam score is read only after the trusted grading RPC marks the attempt graded.
-- * Quiz reward is one per quiz; exam reward is one per unique question-set fingerprint.
-- * Flashcards award at most 50 XP per deck across distinct card fronts.
-- * Existing completed work is not retroactively paid by this migration.
