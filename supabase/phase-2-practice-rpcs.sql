-- Mr. Matt's eLearning Portal 2.0
-- Phase 2: secure practice-result processing
-- Requires Phase 1 student-revision-foundation.sql to have been run.
-- Additive: does not replace start_quiz_attempt / submit_quiz_answer / finish_quiz_attempt.

begin;

-- One row per question in a practice attempt. This prevents repeat submissions
-- from inflating topic mastery while allowing a later correct retry to upgrade
-- an earlier incorrect result.
create table if not exists public.student_question_result_events (
  id uuid primary key default gen_random_uuid(),
  student_id uuid not null references public.profiles(id) on delete cascade,
  attempt_id uuid not null references public.quiz_attempts(id) on delete cascade,
  quiz_id uuid not null references public.quizzes(id) on delete cascade,
  question_id uuid not null references public.quiz_questions(id) on delete cascade,
  grade smallint not null check (grade in (9,11)),
  subject text not null,
  topic text,
  is_correct boolean not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (attempt_id, question_id)
);

create index if not exists student_question_result_events_student_idx
  on public.student_question_result_events (student_id, created_at desc);

alter table public.student_question_result_events enable row level security;
grant select on public.student_question_result_events to authenticated;

drop policy if exists "Students read own question result events" on public.student_question_result_events;
create policy "Students read own question result events"
on public.student_question_result_events for select to authenticated
using (student_id = auth.uid());

-- Normalize answers in one place. The comparison remains server-side.
create or replace function public.normalize_practice_answer(p_value text)
returns text
language sql
immutable
parallel safe
as $$
  select lower(regexp_replace(trim(coalesce(p_value, '')), '\\s+', ' ', 'g'));
$$;

-- This RPC is called immediately after submit_quiz_answer. It independently
-- verifies the submitted answer against the teacher-only answer key. The client
-- cannot claim a correct answer or supply a correct answer/explanation.
create or replace function public.record_practice_result(
  p_attempt_id uuid,
  p_question_id uuid,
  p_answer text
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid uuid := auth.uid();
  v_attempt public.quiz_attempts%rowtype;
  v_quiz public.quizzes%rowtype;
  v_question public.quiz_questions%rowtype;
  v_key jsonb;
  v_expected text;
  v_accepted jsonb;
  v_correct_text text;
  v_explanation text;
  v_answer text := trim(coalesce(p_answer, ''));
  v_is_correct boolean := false;
  v_old_correct boolean;
  v_event_inserted boolean := false;
  v_event_upgraded boolean := false;
  v_grade smallint;
  v_subject text;
  v_topic text;
  v_explanation_source text;
  v_skin_tier text;
  v_mastered_topics integer;
  v_revision_count integer;
  v_exam_count integer;
begin
  if v_uid is null then
    raise exception 'Authentication required';
  end if;

  select * into v_attempt
  from public.quiz_attempts
  where id = p_attempt_id and user_id = v_uid
  for update;

  if not found then
    raise exception 'Quiz attempt not found or not owned by this student';
  end if;

  if coalesce(v_attempt.completed, false) then
    raise exception 'This quiz attempt has already been completed';
  end if;

  select * into v_quiz
  from public.quizzes
  where id = v_attempt.quiz_id and status = 'published';

  if not found then
    raise exception 'Published quiz not found';
  end if;

  select * into v_question
  from public.quiz_questions
  where id = p_question_id and quiz_id = v_quiz.id;

  if not found then
    raise exception 'Question does not belong to this quiz';
  end if;

  select p.grade into v_grade
  from public.profiles p
  where p.id = v_uid and p.role::text = 'student';

  if v_grade is null or v_grade <> v_quiz.grade then
    raise exception 'This quiz is not assigned to your grade';
  end if;

  v_subject := coalesce(v_quiz.subject, 'general');
  v_topic := nullif(trim(coalesce(v_question.topic, v_quiz.topic, '')), '');

  select answer_key -> p_question_id::text
    into v_key
  from public.quiz_answer_keys
  where content_id = v_quiz.id;

  if v_key is null then
    raise exception 'The answer key is unavailable. Please contact your teacher.';
  end if;

  v_expected := coalesce(v_key ->> 'answer', '');
  v_accepted := coalesce(v_key -> 'accepted_answers', '[]'::jsonb);
  v_correct_text := v_expected;

  -- Teacher MCQ keys are stored as A/B/C/D. Resolve the letter to the
  -- actual displayed option text before comparing with the student's choice.
  if v_question.question_type = 'mcq'
     and v_expected ~* '^[A-D]$'
     and jsonb_typeof(v_question.options) = 'array' then
    v_correct_text := v_question.options ->> (ascii(upper(v_expected)) - ascii('A'));
  end if;

  if public.normalize_practice_answer(v_answer) =
     public.normalize_practice_answer(v_correct_text) then
    v_is_correct := true;
  elsif jsonb_typeof(v_accepted) = 'array' then
    select exists (
      select 1
      from jsonb_array_elements_text(v_accepted) a(value)
      where public.normalize_practice_answer(v_answer) =
            public.normalize_practice_answer(a.value)
    ) into v_is_correct;
  end if;

  v_explanation := nullif(trim(coalesce(v_key ->> 'explanation', '')), '');

  if v_explanation is null then
    select qe.explanation into v_explanation
    from public.question_explanations qe
    where qe.question_id = p_question_id
      and qe.grade = v_quiz.grade
      and qe.approval_status = 'approved'
    order by qe.reviewed_at desc nulls last, qe.created_at desc
    limit 1;
  end if;

  -- Record exactly one mastery event per question per attempt.
  insert into public.student_question_result_events
    (student_id, attempt_id, quiz_id, question_id, grade, subject, topic, is_correct)
  values
    (v_uid, p_attempt_id, v_quiz.id, p_question_id, v_grade, v_subject, v_topic, v_is_correct)
  on conflict (attempt_id, question_id) do nothing;

  v_event_inserted := found;

  if not v_event_inserted then
    select is_correct into v_old_correct
    from public.student_question_result_events
    where attempt_id = p_attempt_id and question_id = p_question_id
    for update;

    -- A wrong answer may be corrected on a later retry. Upgrade the existing
    -- event once, without increasing attempted-question count again.
    if v_is_correct and not coalesce(v_old_correct, false) then
      update public.student_question_result_events
      set is_correct = true, updated_at = now()
      where attempt_id = p_attempt_id and question_id = p_question_id;
      v_old_correct := false;
      v_event_upgraded := true;
    else
      v_event_inserted := false;
    end if;
  end if;

  if v_event_inserted then
    insert into public.student_topic_mastery
      (student_id, grade, subject, topic, questions_attempted, questions_correct,
       mastery_percent, last_practised_at, mastered_at, updated_at)
    values
      (v_uid, v_grade, v_subject, coalesce(v_topic, 'General'),
       1, case when v_is_correct then 1 else 0 end,
       case when v_is_correct then 100 else 0 end,
       now(), case when v_is_correct then now() else null end, now())
    on conflict (student_id, subject, topic) do update set
      questions_attempted = public.student_topic_mastery.questions_attempted + 1,
      questions_correct = public.student_topic_mastery.questions_correct + case when v_is_correct then 1 else 0 end,
      mastery_percent = round(
        (public.student_topic_mastery.questions_correct + case when v_is_correct then 1 else 0 end)::numeric
        / (public.student_topic_mastery.questions_attempted + 1) * 100, 2
      ),
      last_practised_at = now(),
      mastered_at = case
        when (public.student_topic_mastery.questions_correct + case when v_is_correct then 1 else 0 end)::numeric
             / (public.student_topic_mastery.questions_attempted + 1) >= 0.8
        then coalesce(public.student_topic_mastery.mastered_at, now())
        else null
      end,
      updated_at = now();
  elsif v_event_upgraded then
    -- Upgrade an earlier incorrect event to correct without changing attempts.
    update public.student_topic_mastery
    set questions_correct = questions_correct + 1,
        mastery_percent = round((questions_correct + 1)::numeric / questions_attempted * 100, 2),
        mastered_at = case
          when (questions_correct + 1)::numeric / questions_attempted >= 0.8
          then coalesce(mastered_at, now()) else null end,
        last_practised_at = now(),
        updated_at = now()
    where student_id = v_uid and subject = coalesce(v_subject, 'general')
      and topic = coalesce(v_topic, 'General');
  end if;

  if not v_is_correct then
    insert into public.student_mistakes
      (student_id, quiz_id, question_id, first_attempt_id, latest_attempt_id,
       question_prompt, question_type, question_options, topic, student_answer,
       correct_answer, explanation, occurrence_count, first_missed_at, last_missed_at,
       understood_at, updated_at)
    values
      (v_uid, v_quiz.id, p_question_id, p_attempt_id, p_attempt_id,
       v_question.prompt, v_question.question_type, v_question.options, v_topic,
       v_answer, v_correct_text, v_explanation, 1, now(), now(), null, now())
    on conflict (student_id, question_id) do update set
      latest_attempt_id = excluded.latest_attempt_id,
      student_answer = excluded.student_answer,
      correct_answer = excluded.correct_answer,
      explanation = coalesce(excluded.explanation, public.student_mistakes.explanation),
      occurrence_count = public.student_mistakes.occurrence_count + 1,
      last_missed_at = now(),
      understood_at = null,
      updated_at = now();
  else
    update public.student_mistakes
    set understood_at = coalesce(understood_at, now()), updated_at = now()
    where student_id = v_uid and question_id = p_question_id;
  end if;

  -- Return only the result of this student's submitted answer.
  -- The answer key is never returned to the browser.
  return jsonb_build_object(
    'correct', v_is_correct,
    'saved_to_mistakes', not v_is_correct,
    'explanation', case when v_is_correct then coalesce(v_explanation, '') else null end
  );
end;
$$;

revoke all on function public.record_practice_result(uuid, uuid, text) from public, anon;
grant execute on function public.record_practice_result(uuid, uuid, text) to authenticated;

-- Students can only mark their own notebook item as understood.
create or replace function public.mark_mistake_understood(p_mistake_id uuid)
returns boolean
language plpgsql
security definer
set search_path = public
as $$
begin
  if auth.uid() is null then raise exception 'Authentication required'; end if;
  update public.student_mistakes
  set understood_at = now(), updated_at = now()
  where id = p_mistake_id and student_id = auth.uid();
  return found;
end;
$$;

revoke all on function public.mark_mistake_understood(uuid) from public, anon;
grant execute on function public.mark_mistake_understood(uuid) to authenticated;

-- Students can read their own topic mastery and mistake notebook through
-- the existing Phase 1 SELECT policies. Correct answers are only in their
-- own mistake rows, never in the public quiz-question query.

commit;
