-- Phase 2L — Explicitly skip a quiz question and save it to Need to Review.
-- Requires student-revision-foundation.sql and phase-2-practice-rpcs.sql.
-- The answer key remains server-side; the RPC stores the teacher's answer only
-- in the student's private mistake notebook.

begin;

create or replace function public.skip_quiz_question(
  p_attempt_id uuid,
  p_question_id uuid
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
  v_correct_text text;
  v_option jsonb;
  v_explanation text;
  v_grade smallint;
  v_subject text;
  v_topic text;
  v_new_answers jsonb;
  v_event_inserted boolean := false;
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

  v_expected := coalesce(v_key ->> 'answer', '');
  v_correct_text := nullif(v_expected, '');

  -- Resolve a teacher's A-D key to the visible option label for the
  -- student's private revision notebook.
  if v_question.question_type = 'mcq' and v_expected ~* '^[A-D]$' then
    if jsonb_typeof(v_question.options) = 'array' then
      v_option := v_question.options -> (ascii(upper(v_expected)) - ascii('A'));
    elsif jsonb_typeof(v_question.options) = 'object' then
      v_option := v_question.options -> upper(v_expected);
    end if;

    if jsonb_typeof(v_option) = 'string' then
      v_correct_text := v_option #>> '{}';
    elsif jsonb_typeof(v_option) = 'object' then
      v_correct_text := coalesce(
        v_option ->> 'text',
        v_option ->> 'option_text',
        v_option ->> 'option',
        v_option ->> 'content',
        v_option ->> 'description',
        v_option ->> 'label',
        v_option ->> 'value',
        v_option ->> 'id',
        v_expected
      );
    end if;
  end if;

  v_correct_text := nullif(regexp_replace(coalesce(v_correct_text, ''), '^[A-D][.)、:]\s*', '', 'i'), '');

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

  -- A skip is an unanswered/incorrect practice outcome, never a correct answer.
  insert into public.student_question_result_events
    (student_id, attempt_id, quiz_id, question_id, grade, subject, topic, is_correct)
  values
    (v_uid, p_attempt_id, v_quiz.id, p_question_id, v_grade, v_subject, v_topic, false)
  on conflict (attempt_id, question_id) do nothing;
  v_event_inserted := found;

  if v_event_inserted then
    insert into public.student_topic_mastery
      (student_id, grade, subject, topic, questions_attempted, questions_correct,
       mastery_percent, last_practised_at, mastered_at, updated_at)
    values
      (v_uid, v_grade, v_subject, coalesce(v_topic, 'General'),
       1, 0, 0, now(), null, now())
    on conflict (student_id, subject, topic) do update set
      questions_attempted = public.student_topic_mastery.questions_attempted + 1,
      mastery_percent = round(
        public.student_topic_mastery.questions_correct::numeric
        / (public.student_topic_mastery.questions_attempted + 1) * 100, 2
      ),
      mastered_at = null,
      last_practised_at = now(),
      updated_at = now();
  end if;

  insert into public.student_mistakes
    (student_id, quiz_id, question_id, first_attempt_id, latest_attempt_id,
     question_prompt, question_type, question_options, topic, student_answer,
     correct_answer, explanation, occurrence_count, first_missed_at, last_missed_at,
     understood_at, updated_at)
  values
    (v_uid, v_quiz.id, p_question_id, p_attempt_id, p_attempt_id,
     v_question.prompt, v_question.question_type, v_question.options, v_topic,
     'I don’t know', v_correct_text, v_explanation, 1, now(), now(), null, now())
  on conflict (student_id, question_id) do update set
    latest_attempt_id = excluded.latest_attempt_id,
    student_answer = excluded.student_answer,
    correct_answer = coalesce(excluded.correct_answer, public.student_mistakes.correct_answer),
    explanation = coalesce(excluded.explanation, public.student_mistakes.explanation),
    occurrence_count = public.student_mistakes.occurrence_count + 1,
    last_missed_at = now(),
    understood_at = null,
    updated_at = now();

  v_new_answers := coalesce(v_attempt.answers, '{}'::jsonb) ||
    jsonb_build_object(
      p_question_id::text,
      coalesce(v_attempt.answers -> p_question_id::text, '{}'::jsonb) ||
      jsonb_build_object(
        'answer', 'I don’t know',
        'correct', false,
        'skipped', true,
        'attempts', coalesce(
          (v_attempt.answers -> p_question_id::text ->> 'attempts')::integer,
          0
        ) + 1
      )
    );

  update public.quiz_attempts
  set answers = v_new_answers,
      correct_count = (
        select count(*)::integer
        from jsonb_each(v_new_answers) entry
        where entry.value ->> 'correct' = 'true'
      )
  where id = p_attempt_id and user_id = v_uid;

  return jsonb_build_object(
    'skipped', true,
    'saved_to_mistakes', true
  );
end;
$$;

revoke all on function public.skip_quiz_question(uuid, uuid) from public, anon;
grant execute on function public.skip_quiz_question(uuid, uuid) to authenticated;

commit;
