-- Correct XP reward rules and make activity awards small, one-time and server-authoritative.
-- Question counters remain achievements/progress only; they do not generate XP.
begin;

-- Preserve every historical reward source, including daily_login, and allow daily_streak
-- plus a dedicated recovery source for new, replay-safe rewards.
alter table public.student_xp_ledger
  drop constraint if exists student_xp_ledger_source_type_check;
alter table public.student_xp_ledger
  add constraint student_xp_ledger_source_type_check
  check (source_type in ('quiz','exam','flashcard','achievement','customization','teacher_adjustment','daily_login','daily_streak','recovery'));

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
  if p_student_id is null or p_source_key is null or length(trim(p_source_key))=0 then
    raise exception 'A student and unique XP source are required';
  end if;
  if p_xp is null or p_xp<=0 then return false; end if;
  if p_source_type not in ('quiz','exam','flashcard','achievement','customization','teacher_adjustment','daily_login','daily_streak','recovery') then
    raise exception 'Unsupported XP source';
  end if;
  if not exists (
    select 1 from public.profiles p
    where p.id=p_student_id and p.role::text='student' and p.grade in (9,11)
  ) then raise exception 'Eligible student profile not found'; end if;

  insert into public.student_xp_accounts(student_id)
  values(p_student_id) on conflict(student_id) do nothing;

  insert into public.student_xp_ledger(student_id,source_type,source_key,xp_awarded,details)
  values(p_student_id,p_source_type,p_source_key,p_xp,coalesce(p_details,'{}'::jsonb))
  on conflict(student_id,source_type,source_key) do nothing;

  get diagnostics v_inserted=row_count;
  if v_inserted=0 then return false; end if;

  update public.student_xp_accounts
  set total_xp=total_xp+p_xp,updated_at=now()
  where student_id=p_student_id;
  return true;
end;
$$;
revoke all on function public._apply_student_xp(uuid,text,text,integer,jsonb) from public,anon,authenticated;

create or replace function public.award_review_resolution_xp()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if new.understood_at is null or old.understood_at is not null then return new; end if;
  perform public._apply_student_xp(
    new.student_id,'recovery','mistake-resolved:'||new.id::text,2,
    jsonb_build_object('mistake_id',new.id,'reward_rule','review_resolution')
  );
  return new;
end;
$$;
revoke all on function public.award_review_resolution_xp() from public,anon,authenticated;

drop trigger if exists trg_award_student_mistake_resolution_xp on public.student_mistakes;
create trigger trg_award_student_mistake_resolution_xp
after update of understood_at on public.student_mistakes
for each row
when (new.understood_at is not null and old.understood_at is null)
execute function public.award_review_resolution_xp();

drop trigger if exists trg_award_exam_review_resolution_xp on public.student_exam_reviews;
create trigger trg_award_exam_review_resolution_xp
after update of understood_at on public.student_exam_reviews
for each row
when (new.understood_at is not null and old.understood_at is null)
execute function public.award_review_resolution_xp();

-- 1. Rebalance achievement rewards.
alter table public.achievement_definitions
  drop constraint if exists achievement_definitions_xp_reward_check;

update public.achievement_definitions
set xp_reward = case
  when condition_type in (
    'chemistry_questions','biology_questions','quiz_questions',
    'quiz_correct','correct_answers','revision_questions'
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

-- 2. A completed quiz earns a flat 10 XP, once per quiz per student.
-- No XP is awarded for individual question answers.
create or replace function public.award_quiz_completion_xp()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if new.completed is not true or old.completed is true then return new; end if;
  perform public._apply_student_xp(
    new.user_id,'quiz',new.quiz_id::text,10,
    jsonb_build_object('attempt_id',new.id,'reward_rule','quiz_completion')
  );
  return new;
end;
$$;

drop trigger if exists trg_award_quiz_completion_xp on public.quiz_attempts;
create trigger trg_award_quiz_completion_xp
after update of completed on public.quiz_attempts
for each row
when (new.completed is true and old.completed is distinct from true)
execute function public.award_quiz_completion_xp();
revoke all on function public.award_quiz_completion_xp() from public,anon,authenticated;

-- 3. A positively graded, distinct exam question set earns 25 XP once.
create or replace function public.award_exam_completion_xp()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_fingerprint text;
begin
  if new.status <> 'graded' or old.status = 'graded' then return new; end if;
  if coalesce(new.max_score,0) <= 0 or coalesce(new.score,0) <= 0 then return new; end if;

  select encode(digest(string_agg(q.question_id::text,',' order by q.question_id::text),'sha256'),'hex')
    into v_fingerprint
  from public.exam_attempt_questions q
  where q.exam_attempt_id=new.id;

  if v_fingerprint is not null then
    perform public._apply_student_xp(
      new.student_id,'exam',v_fingerprint,25,
      jsonb_build_object('attempt_id',new.id,'score',new.score,'max_score',new.max_score,'grade',new.grade,'reward_rule','exam_completion')
    );
  end if;
  return new;
end;
$$;

drop trigger if exists trg_award_exam_completion_xp on public.exam_attempts;
create trigger trg_award_exam_completion_xp
after update of status on public.exam_attempts
for each row
when (new.status='graded' and old.status is distinct from 'graded')
execute function public.award_exam_completion_xp();
revoke all on function public.award_exam_completion_xp() from public,anon,authenticated;

-- 4. Avatar customization itself earns no XP. Lootbox XP prizes remain separate.
drop trigger if exists trg_award_first_customization_xp on public.student_avatar_profiles;

create or replace function public.award_first_customization_xp()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  return new;
end;
$$;
revoke all on function public.award_first_customization_xp() from public,anon,authenticated;

-- 5. Flashcards earn 5 XP once, only after every distinct card in the deck
-- has been opened. Per-card event uniqueness prevents replay farming.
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
  v_total_cards integer;
begin
  if v_uid is null then raise exception 'Authentication required'; end if;
  if v_front='' then raise exception 'Flashcard content is required'; end if;

  select d.cards into v_cards
  from public.student_flashcard_decks d
  join public.profiles p on p.id=d.student_id
  where d.id=p_deck_id and d.student_id=v_uid
    and p.role::text='student' and p.grade=d.grade
  for update of d;

  if v_cards is null then raise exception 'Flashcard deck not found'; end if;
  if jsonb_typeof(v_cards)<>'array' then raise exception 'Flashcard deck is invalid'; end if;
  if not exists (
    select 1 from jsonb_array_elements(v_cards) card
    where coalesce(card->>'front',card->>'question',card->>'term')=v_front
  ) then raise exception 'That card is not part of this deck'; end if;

  v_fingerprint:=encode(digest(lower(trim(v_front)),'sha256'),'hex');
  insert into public.student_flashcard_xp_events(student_id,deck_id,card_fingerprint)
  values(v_uid,p_deck_id,v_fingerprint)
  on conflict(student_id,deck_id,card_fingerprint) do nothing;
  get diagnostics v_inserted=row_count;

  select count(*) into v_count
  from public.student_flashcard_xp_events
  where student_id=v_uid and deck_id=p_deck_id;

  select count(*) into v_total_cards
  from (
    select distinct lower(trim(coalesce(card->>'front',card->>'question',card->>'term'))) as front
    from jsonb_array_elements(v_cards) card
    where coalesce(card->>'front',card->>'question',card->>'term') is not null
  ) deck_cards;

  if v_total_cards>0 and v_count>=v_total_cards then
    perform public._apply_student_xp(
      v_uid,'flashcard','deck-complete:'||p_deck_id::text,5,
      jsonb_build_object('deck_id',p_deck_id,'cards_reviewed',v_total_cards,'reward_rule','flashcard_set_completion')
    );
    if v_inserted=1 then return 5; end if;
  end if;
  return 0;
end;
$$;

revoke all on function public.record_flashcard_xp_event(uuid,text) from public,anon;
grant execute on function public.record_flashcard_xp_event(uuid,text) to authenticated;

-- 6. Existing ledger uniqueness (student_id,source_type,source_key) is retained.
-- It makes quiz, exam, flashcard-set and achievement awards idempotent.

commit;
