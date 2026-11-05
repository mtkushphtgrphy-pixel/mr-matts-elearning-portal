-- Fix objective quiz grading for every option shape supported by student.html.
-- Replaces only the server-side result checker; answer keys remain server-only.
begin;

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
  v_option jsonb;
  v_explanation text;
  v_answer text := trim(coalesce(p_answer, ''));
  v_is_correct boolean := false;
  v_event_inserted boolean := false;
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

  -- Teacher MCQ keys are stored as A/B/C/D. Resolve the letter against
  -- every option shape supported by the student renderer: string arrays,
  -- object arrays (text/label/value fields), and A-D keyed objects.
  if v_question.question_type = 'mcq' and v_expected ~* '^[A-D]

  if v_is_correct or public.normalize_practice_answer(v_answer) =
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

  -- Preserve the first submitted answer for first-attempt accuracy.
  -- A later retry must not erase an earlier incorrect result.
  insert into public.student_question_result_events
    (student_id, attempt_id, quiz_id, question_id, grade, subject, topic, is_correct)
  values
    (v_uid, p_attempt_id, v_quiz.id, p_question_id, v_grade, v_subject, v_topic, v_is_correct)
  on conflict (attempt_id, question_id) do nothing;

  v_event_inserted := found;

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
grant execute on function public.record_practice_result(uuid, uuid, text) to authenticated; then
    if jsonb_typeof(v_question.options) = 'array' then
      v_option := v_question.options -> (ascii(upper(v_expected)) - ascii('A'));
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
    elsif jsonb_typeof(v_question.options) = 'object' then
      v_option := v_question.options -> upper(v_expected);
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
  end if;

  -- Also accept a directly submitted A-D key for compatible clients, while
  -- the current student UI continues to submit the selected visible label.
  if v_question.question_type = 'mcq'
     and public.normalize_practice_answer(v_answer) =
         public.normalize_practice_answer(v_expected) then
    v_is_correct := true;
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

  -- Preserve the first submitted answer for first-attempt accuracy.
  -- A later retry must not erase an earlier incorrect result.
  insert into public.student_question_result_events
    (student_id, attempt_id, quiz_id, question_id, grade, subject, topic, is_correct)
  values
    (v_uid, p_attempt_id, v_quiz.id, p_question_id, v_grade, v_subject, v_topic, v_is_correct)
  on conflict (attempt_id, question_id) do nothing;

  v_event_inserted := found;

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

commit;
