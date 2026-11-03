-- AI semantic marking for short-answer practice.
-- Run after phase-2-practice-rpcs.sql and phase-2c-achievements-avatars.sql.
-- Only the Cloudflare Pages Function using the Supabase service-role key may call
-- record_ai_practice_result. Students cannot submit their own correctness verdict.

begin;

create or replace function public.record_ai_practice_result(
  p_student_id uuid,
  p_attempt_id uuid,
  p_question_id uuid,
  p_answer text,
  p_is_correct boolean,
  p_feedback text
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_attempt public.quiz_attempts%rowtype;
  v_quiz public.quizzes%rowtype;
  v_question public.quiz_questions%rowtype;
  v_key jsonb;
  v_expected text;
  v_explanation text;
  v_grade smallint;
  v_subject text;
  v_topic text;
  v_inserted boolean := false;
  v_upgraded boolean := false;
  v_old_correct boolean;
  v_answer text := trim(coalesce(p_answer, ''));
  v_correct boolean := coalesce(p_is_correct, false);
  v_feedback text := nullif(trim(coalesce(p_feedback, '')), '');
begin
  if p_student_id is null or p_attempt_id is null or p_question_id is null then
    raise exception 'Missing student, attempt, or question.';
  end if;

  select * into v_attempt
  from public.quiz_attempts
  where id = p_attempt_id
    and user_id = p_student_id
  for update;

  if not found then raise exception 'Quiz attempt not found.'; end if;
  if coalesce(v_attempt.completed, false) then raise exception 'This quiz attempt is complete.'; end if;

  select * into v_quiz
  from public.quizzes
  where id = v_attempt.quiz_id and status = 'published';
  if not found then raise exception 'Published quiz not found.'; end if;

  select * into v_question
  from public.quiz_questions
  where id = p_question_id and quiz_id = v_quiz.id;
  if not found then raise exception 'Question does not belong to this quiz.'; end if;
  if v_question.question_type <> 'short_answer' then
    raise exception 'AI marking is only enabled for short-answer questions.';
  end if;

  select grade into v_grade from public.profiles
  where id = p_student_id and role::text = 'student';
  if v_grade is null or v_grade <> v_quiz.grade then
    raise exception 'Student grade does not match this quiz.';
  end if;

  select answer_key -> p_question_id::text into v_key
  from public.quiz_answer_keys where content_id = v_quiz.id;
  if v_key is null then raise exception 'Teacher answer key unavailable.'; end if;

  v_expected := coalesce(v_key ->> 'answer', '');
  v_explanation := coalesce(
    nullif(trim(coalesce(v_key ->> 'explanation', '')), ''),
    v_feedback,
    'Your teacher has not added an explanation yet.'
  );
  v_subject := coalesce(v_quiz.subject, 'general');
  v_topic := nullif(trim(coalesce(v_question.topic, v_quiz.topic, '')), '');

  insert into public.student_question_result_events
    (student_id, attempt_id, quiz_id, question_id, grade, subject, topic, is_correct)
  values
    (p_student_id, p_attempt_id, v_quiz.id, p_question_id, v_grade, v_subject, v_topic, v_correct)
  on conflict (attempt_id, question_id) do nothing;
  v_inserted := found;

  if not v_inserted then
    select is_correct into v_old_correct
    from public.student_question_result_events
    where attempt_id = p_attempt_id and question_id = p_question_id
    for update;
    if v_correct and not coalesce(v_old_correct, false) then
      update public.student_question_result_events
      set is_correct = true, updated_at = now()
      where attempt_id = p_attempt_id and question_id = p_question_id;
      v_upgraded := true;
    end if;
  end if;

  if v_inserted then
    insert into public.student_topic_mastery
      (student_id, grade, subject, topic, questions_attempted, questions_correct,
       mastery_percent, last_practised_at, mastered_at, updated_at)
    values
      (p_student_id, v_grade, v_subject, coalesce(v_topic, 'General'),
       1, case when v_correct then 1 else 0 end,
       case when v_correct then 100 else 0 end,
       now(), case when v_correct then now() else null end, now())
    on conflict (student_id, subject, topic) do update set
      questions_attempted = public.student_topic_mastery.questions_attempted + 1,
      questions_correct = public.student_topic_mastery.questions_correct + case when v_correct then 1 else 0 end,
      mastery_percent = round(
        (public.student_topic_mastery.questions_correct + case when v_correct then 1 else 0 end)::numeric
        / (public.student_topic_mastery.questions_attempted + 1) * 100, 2
      ),
      last_practised_at = now(),
      mastered_at = case
        when (public.student_topic_mastery.questions_correct + case when v_correct then 1 else 0 end)::numeric
             / (public.student_topic_mastery.questions_attempted + 1) >= 0.8
        then coalesce(public.student_topic_mastery.mastered_at, now()) else null end,
      updated_at = now();
  elsif v_upgraded then
    update public.student_topic_mastery
    set questions_correct = questions_correct + 1,
        mastery_percent = round((questions_correct + 1)::numeric / questions_attempted * 100, 2),
        mastered_at = case when (questions_correct + 1)::numeric / questions_attempted >= 0.8
          then coalesce(mastered_at, now()) else null end,
        last_practised_at = now(), updated_at = now()
    where student_id = p_student_id and subject = v_subject
      and topic = coalesce(v_topic, 'General');
  end if;

  if not v_correct then
    insert into public.student_mistakes
      (student_id, quiz_id, question_id, first_attempt_id, latest_attempt_id,
       question_prompt, question_type, question_options, topic, student_answer,
       correct_answer, explanation, occurrence_count, first_missed_at, last_missed_at,
       understood_at, updated_at)
    values
      (p_student_id, v_quiz.id, p_question_id, p_attempt_id, p_attempt_id,
       v_question.prompt, v_question.question_type, v_question.options, v_topic,
       v_answer, v_expected, v_explanation, 1, now(), now(), null, now())
    on conflict (student_id, question_id) do update set
      latest_attempt_id = excluded.latest_attempt_id,
      student_answer = excluded.student_answer,
      correct_answer = excluded.correct_answer,
      explanation = coalesce(excluded.explanation, public.student_mistakes.explanation),
      occurrence_count = public.student_mistakes.occurrence_count + 1,
      last_missed_at = now(), understood_at = null, updated_at = now();
  else
    update public.student_mistakes
    set understood_at = coalesce(understood_at, now()), updated_at = now()
    where student_id = p_student_id and question_id = p_question_id;
  end if;

  -- Keep the quiz attempt's canonical answer snapshot in sync with the AI
  -- verdict. finish_quiz_attempt reads quiz_attempts, while the mastery event
  -- above is a separate analytics record.
  update public.quiz_attempts
  set answers = coalesce(v_attempt.answers, '{}'::jsonb) ||
        jsonb_build_object(
          p_question_id::text,
          coalesce(v_attempt.answers -> p_question_id::text, '{}'::jsonb) ||
          jsonb_build_object(
            'answer', v_answer,
            'correct', v_correct,
            'attempts', coalesce(
              (v_attempt.answers -> p_question_id::text ->> 'attempts')::integer,
              0
            ) + 1
          )
        ),
      correct_count = (
        select count(*)::integer
        from jsonb_each(
          coalesce(v_attempt.answers, '{}'::jsonb) ||
          jsonb_build_object(
            p_question_id::text,
            coalesce(v_attempt.answers -> p_question_id::text, '{}'::jsonb) ||
            jsonb_build_object('answer', v_answer, 'correct', v_correct)
          )
        ) as answer_entry(question_id, response)
        where answer_entry.response ->> 'correct' = 'true'
      )
  where id = p_attempt_id and user_id = p_student_id;

  return jsonb_build_object(
    'correct', v_correct,
    'saved_to_mistakes', not v_correct,
    'explanation', coalesce(v_feedback, v_explanation, '')
  );
end;
$$;

revoke all on function public.record_ai_practice_result(uuid,uuid,uuid,text,boolean,text) from public, anon, authenticated;
grant execute on function public.record_ai_practice_result(uuid,uuid,uuid,text,boolean,text) to service_role;

commit;
