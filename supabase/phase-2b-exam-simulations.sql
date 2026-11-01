-- Mr. Matt's eLearning Portal 2.0
-- Phase 2B: secure exam simulation engine
-- Requires student-revision-foundation.sql to have been run successfully.
-- Uses only published quiz questions and keeps answer keys server-side.

begin;

create or replace function public.start_exam_simulation(
  p_question_count integer default 20,
  p_duration_seconds integer default 3600,
  p_topics jsonb default '[]'::jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid uuid := auth.uid();
  v_profile public.profiles%rowtype;
  v_grade smallint;
  v_style text;
  v_subject text;
  v_attempt_id uuid;
  v_selected_count integer;
  v_max_score numeric(8,2);
  v_questions jsonb;
begin
  if v_uid is null then raise exception 'Authentication required'; end if;
  if p_question_count is null or p_question_count < 1 or p_question_count > 100 then
    raise exception 'Choose between 1 and 100 questions';
  end if;
  if p_duration_seconds is not null and (p_duration_seconds < 60 or p_duration_seconds > 14400) then
    raise exception 'Duration must be between 1 minute and 4 hours';
  end if;
  if p_topics is null or jsonb_typeof(p_topics) <> 'array' then
    raise exception 'Topics must be provided as a list';
  end if;

  select * into v_profile from public.profiles
  where id = v_uid and role::text = 'student';
  if not found then raise exception 'Student profile not found'; end if;
  v_grade := v_profile.grade;
  if v_grade = 9 then
    v_style := 'IGCSE'; v_subject := 'biology';
  elsif v_grade = 11 then
    v_style := 'IB'; v_subject := 'chemistry';
  else
    raise exception 'Exam simulations are not configured for your grade';
  end if;

  -- Select randomly from the student's published subject/grade question bank.
  -- A question must have a corresponding teacher-only answer key.
  with eligible as (
    select qq.id, qq.quiz_id, qq.position, qq.question_type, qq.prompt,
           qq.topic, qq.marks, qq.options, qq.hints,
           q.title as quiz_title,
           ak.answer_key -> qq.id::text as answer_key
    from public.quiz_questions qq
    join public.quizzes q on q.id = qq.quiz_id
    join public.quiz_answer_keys ak on ak.content_id = q.id
    where q.status = 'published'
      and q.grade = v_grade
      and lower(coalesce(q.subject, '')) = v_subject
      and (jsonb_array_length(p_topics) = 0
           or coalesce(qq.topic, q.topic, 'General') in
              (select jsonb_array_elements_text(p_topics)))
      and (ak.answer_key -> qq.id::text) is not null
  ),
  chosen as (
    select * from eligible order by random() limit p_question_count
  )
  select count(*), coalesce(sum(greatest(coalesce(marks,1),1)),0)
  into v_selected_count, v_max_score
  from chosen;

  if v_selected_count = 0 then
    raise exception 'There are no eligible published questions for your subject yet';
  end if;
  if v_selected_count < p_question_count then
    raise exception 'Only % eligible questions are available for your selected topics. Choose fewer questions or more topics.', v_selected_count;
  end if;

  insert into public.exam_attempts
    (student_id, grade, exam_style, subject, title, question_count,
     duration_seconds, selected_topics, difficulty, status)
  values
    (v_uid, v_grade, v_style, v_subject,
     v_style || ' ' || initcap(v_subject) || ' Practice Simulation',
     p_question_count, p_duration_seconds, p_topics, 'mixed', 'in_progress')
  returning id into v_attempt_id;

  with eligible as (
    select qq.id, qq.question_type, qq.prompt, qq.topic, qq.marks, qq.options,
           q.topic as quiz_topic, q.title as quiz_title
    from public.quiz_questions qq
    join public.quizzes q on q.id = qq.quiz_id
    join public.quiz_answer_keys ak on ak.content_id = q.id
    where q.status = 'published'
      and q.grade = v_grade
      and lower(coalesce(q.subject, '')) = v_subject
      and (jsonb_array_length(p_topics) = 0
           or coalesce(qq.topic, q.topic, 'General') in
              (select jsonb_array_elements_text(p_topics)))
      and (ak.answer_key -> qq.id::text) is not null
  ),
  chosen as (
    select * from eligible order by random() limit p_question_count
  )
  insert into public.exam_attempt_questions
    (exam_attempt_id, question_id, position, marks, question_snapshot)
  select v_attempt_id, id, row_number() over (order by random()),
         greatest(coalesce(marks,1),1),
         jsonb_build_object(
           'prompt', prompt,
           'question_type', question_type,
           'topic', coalesce(topic, quiz_topic, 'General'),
           'options', coalesce(options, '[]'::jsonb),
           'marks', greatest(coalesce(marks,1),1),
           'source_quiz_title', quiz_title
         )
  from chosen;

  select jsonb_agg(jsonb_build_object(
    'id', q.id, 'position', q.position, 'marks', q.marks,
    'prompt', q.question_snapshot ->> 'prompt',
    'question_type', q.question_snapshot ->> 'question_type',
    'topic', q.question_snapshot ->> 'topic',
    'options', q.question_snapshot -> 'options'
  ) order by q.position)
  into v_questions
  from public.exam_attempt_questions q
  where q.exam_attempt_id = v_attempt_id;

  return jsonb_build_object(
    'attempt_id', v_attempt_id,
    'exam_style', v_style,
    'subject', v_subject,
    'grade', v_grade,
    'question_count', v_selected_count,
    'duration_seconds', p_duration_seconds,
    'started_at', now(),
    'questions', coalesce(v_questions, '[]'::jsonb)
  );
end;
$$;

create or replace function public.save_exam_response(
  p_exam_attempt_id uuid,
  p_exam_question_id uuid,
  p_answer text
)
returns boolean
language plpgsql
security definer
set search_path = public
as $$
declare
  v_attempt public.exam_attempts%rowtype;
begin
  if auth.uid() is null then raise exception 'Authentication required'; end if;
  select * into v_attempt from public.exam_attempts
  where id = p_exam_attempt_id and student_id = auth.uid()
  for update;
  if not found then raise exception 'Exam attempt not found'; end if;
  if v_attempt.status <> 'in_progress' then raise exception 'This exam is no longer accepting answers'; end if;
  if v_attempt.duration_seconds is not null
     and now() > v_attempt.started_at + make_interval(secs => v_attempt.duration_seconds) then
    raise exception 'The exam time has expired. Submit your exam to see your result.';
  end if;
  if not exists (
    select 1 from public.exam_attempt_questions
    where id = p_exam_question_id and exam_attempt_id = p_exam_attempt_id
  ) then raise exception 'Question does not belong to this exam'; end if;

  insert into public.exam_attempt_responses
    (exam_attempt_question_id, student_answer, answered_at, updated_at)
  values (p_exam_question_id, left(coalesce(p_answer,''), 10000), now(), now())
  on conflict (exam_attempt_question_id) do update
    set student_answer = excluded.student_answer,
        answered_at = excluded.answered_at,
        updated_at = now();
  return true;
end;
$$;

create or replace function public.submit_exam_simulation(p_exam_attempt_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_attempt public.exam_attempts%rowtype;
  v_row record;
  v_answer text;
  v_expected text;
  v_correct_text text;
  v_accepted jsonb;
  v_is_correct boolean;
  v_marks numeric(6,2);
  v_score numeric(8,2) := 0;
  v_max_score numeric(8,2) := 0;
  v_results jsonb := '[]'::jsonb;
  v_questions_total integer := 0;
  v_correct_total integer := 0;
begin
  if auth.uid() is null then raise exception 'Authentication required'; end if;
  select * into v_attempt from public.exam_attempts
  where id = p_exam_attempt_id and student_id = auth.uid()
  for update;
  if not found then raise exception 'Exam attempt not found'; end if;

  if v_attempt.status = 'graded' then
    select jsonb_agg(jsonb_build_object(
      'position', q.position,
      'prompt', q.question_snapshot ->> 'prompt',
      'student_answer', coalesce(r.student_answer,''),
      'correct_answer', coalesce(g.correct_answer_snapshot,''),
      'correct', coalesce(g.is_correct,false),
      'marks_awarded', coalesce(g.marks_awarded,0),
      'marks', q.marks,
      'feedback', coalesce(g.feedback,'')
    ) order by q.position)
    into v_results
    from public.exam_attempt_questions q
    left join public.exam_attempt_responses r on r.exam_attempt_question_id=q.id
    left join public.exam_response_grading g on g.exam_attempt_question_id=q.id
    where q.exam_attempt_id=p_exam_attempt_id;
    return jsonb_build_object('status','graded','score',v_attempt.score,'max_score',v_attempt.max_score,
      'percentage',case when v_attempt.max_score > 0 then round(v_attempt.score/v_attempt.max_score*100,1) else 0 end,
      'results',coalesce(v_results,'[]'::jsonb));
  end if;
  if v_attempt.status <> 'in_progress' then raise exception 'This exam cannot be submitted'; end if;
  if v_attempt.duration_seconds is not null
     and now() < v_attempt.started_at + make_interval(secs => v_attempt.duration_seconds) then
    -- Early submission is permitted; this condition intentionally does not block it.
    null;
  end if;

  for v_row in
    select q.id as exam_question_id, q.question_id, q.position, q.marks,
           q.question_snapshot, r.student_answer, ak.answer_key -> q.question_id::text as answer_key
    from public.exam_attempt_questions q
    left join public.exam_attempt_responses r on r.exam_attempt_question_id=q.id
    join public.quizzes z on z.id = (
      select qq.quiz_id from public.quiz_questions qq where qq.id=q.question_id
    )
    join public.quiz_answer_keys ak on ak.content_id=z.id
    where q.exam_attempt_id=p_exam_attempt_id
    order by q.position
  loop
    v_questions_total := v_questions_total + 1;
    v_answer := trim(coalesce(v_row.student_answer,''));
    v_expected := coalesce(v_row.answer_key ->> 'answer','');
    v_accepted := coalesce(v_row.answer_key -> 'accepted_answers','[]'::jsonb);
    v_correct_text := v_expected;

    if v_row.question_snapshot ->> 'question_type' = 'mcq'
       and v_expected ~* '^[A-D]$' then
      if jsonb_typeof(v_row.question_snapshot -> 'options') = 'array' then
        v_correct_text := (v_row.question_snapshot -> 'options') ->> (ascii(upper(v_expected))-ascii('A'));
      elsif jsonb_typeof(v_row.question_snapshot -> 'options') = 'object' then
        v_correct_text := (v_row.question_snapshot -> 'options') ->> upper(v_expected);
      end if;
    end if;

    v_is_correct := false;
    if public.normalize_practice_answer(v_answer) = public.normalize_practice_answer(v_correct_text) then
      v_is_correct := true;
    elsif jsonb_typeof(v_accepted)='array' then
      select exists (
        select 1 from jsonb_array_elements_text(v_accepted) a(value)
        where public.normalize_practice_answer(v_answer)=public.normalize_practice_answer(a.value)
      ) into v_is_correct;
    end if;

    v_marks := case when v_is_correct then v_row.marks else 0 end;
    v_score := v_score + v_marks;
    v_max_score := v_max_score + v_row.marks;
    if v_is_correct then v_correct_total := v_correct_total + 1; end if;

    insert into public.exam_response_grading
      (exam_attempt_question_id,is_correct,marks_awarded,feedback,correct_answer_snapshot,graded_at)
    values (v_row.exam_question_id,v_is_correct,v_marks,
      case when v_is_correct then 'Correct' else coalesce(v_row.answer_key ->> 'explanation','Review the topic and try practising this question again.') end,
      coalesce(v_correct_text,v_expected),now())
    on conflict (exam_attempt_question_id) do update set
      is_correct=excluded.is_correct, marks_awarded=excluded.marks_awarded,
      feedback=excluded.feedback, correct_answer_snapshot=excluded.correct_answer_snapshot,
      graded_at=now();

    v_results := v_results || jsonb_build_array(jsonb_build_object(
      'position',v_row.position,
      'prompt',v_row.question_snapshot ->> 'prompt',
      'student_answer',v_answer,
      'correct_answer',coalesce(v_correct_text,v_expected),
      'correct',v_is_correct,
      'marks_awarded',v_marks,
      'marks',v_row.marks,
      'feedback',case when v_is_correct then 'Correct' else coalesce(v_row.answer_key ->> 'explanation','Review the topic and try practising this question again.') end
    ));
  end loop;

  update public.exam_attempts
  set status='graded', submitted_at=now(), graded_at=now(),
      score=v_score, max_score=v_max_score, updated_at=now()
  where id=p_exam_attempt_id;

  return jsonb_build_object(
    'status','graded','score',v_score,'max_score',v_max_score,
    'percentage',case when v_max_score > 0 then round(v_score/v_max_score*100,1) else 0 end,
    'correct_count',v_correct_total,'question_count',v_questions_total,
    'results',v_results
  );
end;
$$;

-- Restrict direct table writes; all exam lifecycle changes go through RPCs.
revoke all on public.exam_attempts, public.exam_attempt_questions,
  public.exam_attempt_responses, public.exam_response_grading from anon, authenticated;
grant select on public.exam_attempts, public.exam_attempt_questions,
  public.exam_attempt_responses to authenticated;

revoke all on function public.start_exam_simulation(integer,integer,jsonb) from public,anon;
revoke all on function public.save_exam_response(uuid,uuid,text) from public,anon;
revoke all on function public.submit_exam_simulation(uuid) from public,anon;
grant execute on function public.start_exam_simulation(integer,integer,jsonb) to authenticated;
grant execute on function public.save_exam_response(uuid,uuid,text) to authenticated;
grant execute on function public.submit_exam_simulation(uuid) to authenticated;

commit;
