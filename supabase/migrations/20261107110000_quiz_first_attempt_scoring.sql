CREATE OR REPLACE FUNCTION public.record_ai_practice_result(p_student_id uuid, p_attempt_id uuid, p_question_id uuid, p_answer text, p_is_correct boolean, p_feedback text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_attempt public.quiz_attempts%rowtype;
  v_quiz public.quizzes%rowtype;
  v_question public.quiz_questions%rowtype;
  v_key jsonb;
  v_expected text;
  v_option jsonb;
  v_explanation text;
  v_grade smallint;
  v_subject text;
  v_topic text;
  v_inserted boolean := false;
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
  if v_question.question_type not in ('short_answer','mcq') then
    raise exception 'AI marking is only enabled for supported quiz questions.';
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

  -- Store the human-readable correct MCQ option in Need to Review, not just
  -- its A-D key. The AI verdict remains the authoritative correctness result.
  if v_question.question_type='mcq' and v_expected ~* '^[A-D]$' then
    if jsonb_typeof(v_question.options)='array' then
      v_option := v_question.options -> (ascii(upper(v_expected))-ascii('A'));
    elsif jsonb_typeof(v_question.options)='object' then
      v_option := v_question.options -> upper(v_expected);
    end if;

    if jsonb_typeof(v_option)='string' then
      v_expected := v_option #>> '{}';
    elsif jsonb_typeof(v_option)='object' then
      v_expected := coalesce(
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
  v_expected := regexp_replace(v_expected, '^[A-D][.)、:][[:space:]]*', '', 'i');
  v_explanation := coalesce(
    nullif(trim(coalesce(v_key ->> 'explanation', '')), ''),
    v_feedback,
    'Your teacher has not added an explanation yet.'
  );
  v_subject := coalesce(v_quiz.subject, 'general');
  v_topic := nullif(trim(coalesce(
    v_question.topic,
    v_quiz.topic,
    (select nullif(trim(sm.source_title),'')
       from public.quiz_source_metadata sm
      where sm.quiz_id=v_quiz.id
      limit 1),
    v_quiz.title,
    ''
  )), '');

  -- Preserve the first submitted answer for first-attempt accuracy.
  -- Later retries do not overwrite the initial result.
  insert into public.student_question_result_events
    (student_id, attempt_id, quiz_id, question_id, grade, subject, topic, is_correct)
  values
    (p_student_id, p_attempt_id, v_quiz.id, p_question_id, v_grade, v_subject, v_topic, v_correct)
  on conflict (attempt_id, question_id) do nothing;
  v_inserted := found;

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

  -- Preserve the first scored verdict. MCQs already increment attempts in
  -- submit_quiz_answer; short answers are counted here.
  update public.quiz_attempts
  set answers = coalesce(v_attempt.answers, '{}'::jsonb) ||
        jsonb_build_object(
          p_question_id::text,
          coalesce(v_attempt.answers -> p_question_id::text, '{}'::jsonb) ||
          jsonb_build_object(
            'answer', v_answer,
            'correct', v_correct,
            'scoring_correct',
              case when v_inserted then v_correct
                   else coalesce((v_attempt.answers -> p_question_id::text ->> 'scoring_correct')::boolean, false)
              end,
            'attempts',
              coalesce((v_attempt.answers -> p_question_id::text ->> 'attempts')::integer, 0)
              + case when v_question.question_type = 'short_answer' then 1 else 0 end
          )
        ),
      correct_count = (
        select count(*)::integer
        from jsonb_each(
          coalesce(v_attempt.answers, '{}'::jsonb) ||
          jsonb_build_object(
            p_question_id::text,
            coalesce(v_attempt.answers -> p_question_id::text, '{}'::jsonb) ||
            jsonb_build_object(
              'answer', v_answer,
              'correct', v_correct,
              'scoring_correct',
                case when v_inserted then v_correct
                     else coalesce((v_attempt.answers -> p_question_id::text ->> 'scoring_correct')::boolean, false)
                end
            )
          )
        ) as answer_entry(question_id, response)
        where coalesce((answer_entry.response ->> 'scoring_correct')::boolean,
                       (answer_entry.response ->> 'correct')::boolean, false)
      )
  where id = p_attempt_id and user_id = p_student_id;

  return jsonb_build_object(
    'correct', v_correct,
    'saved_to_mistakes', not v_correct,
    'explanation', coalesce(v_feedback, v_explanation, '')
  );
end;
$function$;

CREATE OR REPLACE FUNCTION public.record_practice_result(p_attempt_id uuid, p_question_id uuid, p_answer text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
  v_accepted_match boolean := false;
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
  v_topic := nullif(trim(coalesce(
    v_question.topic,
    v_quiz.topic,
    (select nullif(trim(sm.source_title),'')
       from public.quiz_source_metadata sm
      where sm.quiz_id=v_quiz.id
      limit 1),
    v_quiz.title,
    ''
  )), '');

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
  if v_question.question_type = 'mcq' and v_expected ~* '^[A-D]$' then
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

  -- Match the renderer's removal of leading A./B)/C: option prefixes.
  v_correct_text := regexp_replace(coalesce(v_correct_text, ''), '^[A-D][.)、:]\\s*', '', 'i');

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
  end if;

  -- Accepted alternatives add to a correct match; they must never overwrite
  -- a match already established by the primary answer or the A-D key.
  if jsonb_typeof(v_accepted) = 'array' then
    select exists (
      select 1
      from jsonb_array_elements_text(v_accepted) a(value)
      where public.normalize_practice_answer(v_answer) =
            public.normalize_practice_answer(a.value)
    ) into v_accepted_match;
    v_is_correct := v_is_correct or v_accepted_match;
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
  -- Persist first-attempt scoring separately from the latest retry result.
  update public.quiz_attempts
  set answers = coalesce(v_attempt.answers, '{}'::jsonb) ||
        jsonb_build_object(
          p_question_id::text,
          coalesce(v_attempt.answers -> p_question_id::text, '{}'::jsonb) ||
          jsonb_build_object('scoring_correct',
            case when v_event_inserted then v_is_correct
                 else coalesce((v_attempt.answers -> p_question_id::text ->> 'scoring_correct')::boolean, false)
            end)
        ),
      correct_count = (
        select count(*)::integer
        from jsonb_each(
          coalesce(v_attempt.answers, '{}'::jsonb) ||
          jsonb_build_object(
            p_question_id::text,
            coalesce(v_attempt.answers -> p_question_id::text, '{}'::jsonb) ||
            jsonb_build_object('scoring_correct',
              case when v_event_inserted then v_is_correct
                   else coalesce((v_attempt.answers -> p_question_id::text ->> 'scoring_correct')::boolean, false)
              end)
          )
        ) answer_entry(question_id, response)
        where coalesce((answer_entry.response ->> 'scoring_correct')::boolean,
                       (answer_entry.response ->> 'correct')::boolean, false)
      )
  where id = p_attempt_id and user_id = v_uid;

  return jsonb_build_object(
    'correct', v_is_correct,
    'saved_to_mistakes', not v_is_correct,
    'explanation', case when v_is_correct then coalesce(v_explanation, '') else null end
  );
end;
$function$;

CREATE OR REPLACE FUNCTION public.skip_quiz_question(p_attempt_id uuid, p_question_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
  v_topic := nullif(trim(coalesce(
    v_question.topic,
    v_quiz.topic,
    (select nullif(trim(sm.source_title),'')
       from public.quiz_source_metadata sm
      where sm.quiz_id=v_quiz.id
      limit 1),
    v_quiz.title,
    ''
  )), '');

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
        'scoring_correct', case
          when v_event_inserted then false
          else coalesce((v_attempt.answers -> p_question_id::text ->> 'scoring_correct')::boolean, false)
        end,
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
        where coalesce((entry.value ->> 'scoring_correct')::boolean,
                       (entry.value ->> 'correct')::boolean, false)
      )
  where id = p_attempt_id and user_id = v_uid;

  return jsonb_build_object(
    'skipped', true,
    'saved_to_mistakes', true
  );
end;
$function$;