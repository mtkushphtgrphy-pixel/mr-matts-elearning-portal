-- Mr. Matt's eLearning Portal 2.0
-- Phase 3B: individual student learning profiles.
-- Run once after Phase 1, Phase 2A, Phase 2B and Phase 3A migrations.

begin;

create or replace function public.get_teacher_student_detail(p_student_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_teacher_id uuid := auth.uid();
  v_student public.profiles%rowtype;
  v_result jsonb;
begin
  if v_teacher_id is null then raise exception 'Authentication required'; end if;
  if not exists (
    select 1 from public.profiles
    where id = v_teacher_id and role::text = 'teacher'
  ) then
    raise exception 'Teacher access required';
  end if;
  if p_student_id is null then raise exception 'Choose a student first'; end if;

  select * into v_student
  from public.profiles
  where id = p_student_id and role::text = 'student' and grade in (9,11);

  if not found then raise exception 'Student profile not found'; end if;

  select jsonb_build_object(
    'student', jsonb_build_object(
      'id', v_student.id,
      'display_name', v_student.display_name,
      'username', v_student.username,
      'grade', v_student.grade,
      'created_at', v_student.created_at
    ),
    'summary', jsonb_build_object(
      'quiz_completions', (
        select count(*) from public.quiz_attempts a
        where a.user_id = v_student.id and a.completed is true
      ),
      'quiz_average', (
        select round(avg(100.0*a.score/nullif(a.max_score,0)),1)
        from public.quiz_attempts a
        where a.user_id = v_student.id and a.completed is true and a.max_score > 0
      ),
      'exam_completions', (
        select count(*) from public.exam_attempts e
        where e.student_id = v_student.id and e.status = 'graded'
      ),
      'exam_average', (
        select round(avg(100.0*e.score/nullif(e.max_score,0)),1)
        from public.exam_attempts e
        where e.student_id = v_student.id and e.status = 'graded' and e.max_score > 0
      ),
      'topics_tracked', (
        select count(*) from public.student_topic_mastery m where m.student_id = v_student.id
      ),
      'mastered_topics', (
        select count(*) from public.student_topic_mastery m
        where m.student_id = v_student.id and m.mastery_percent >= 80
      ),
      'topics_needing_support', (
        select count(*) from public.student_topic_mastery m
        where m.student_id = v_student.id and m.questions_attempted > 0 and m.mastery_percent < 60
      ),
      'open_mistakes', (
        select count(*) from public.student_mistakes sm
        where sm.student_id = v_student.id and sm.understood_at is null
      ),
      'last_activity', (
        select max(activity_at) from (
          select a.completed_at as activity_at from public.quiz_attempts a
            where a.user_id = v_student.id and a.completed is true
          union all
          select coalesce(e.graded_at,e.submitted_at,e.started_at) from public.exam_attempts e
            where e.student_id = v_student.id
          union all
          select m.last_practised_at from public.student_topic_mastery m
            where m.student_id = v_student.id
        ) activity
      )
    ),
    'topics', coalesce((
      select jsonb_agg(jsonb_build_object(
        'subject',m.subject,'topic',m.topic,'grade',m.grade,
        'questions_attempted',m.questions_attempted,
        'questions_correct',m.questions_correct,
        'mastery_percent',m.mastery_percent,
        'last_practised_at',m.last_practised_at,
        'mastered_at',m.mastered_at
      ) order by m.mastery_percent asc,m.topic asc)
      from public.student_topic_mastery m where m.student_id = v_student.id
    ), '[]'::jsonb),
    'quiz_history', coalesce((
      select jsonb_agg(jsonb_build_object(
        'attempt_id',a.id,'quiz_title',q.title,'subject',q.subject,'grade',q.grade,
        'score',a.score,'max_score',a.max_score,
        'percentage',case when a.max_score > 0 then round(100.0*a.score/a.max_score,1) else null end,
        'total_questions',a.total_questions,'correct_count',a.correct_count,
        'started_at',a.started_at,'completed_at',a.completed_at
      ) order by a.completed_at desc nulls last)
      from public.quiz_attempts a
      left join public.quizzes q on q.id=a.quiz_id
      where a.user_id=v_student.id and a.completed is true
    ), '[]'::jsonb),
    'exam_history', coalesce((
      select jsonb_agg(jsonb_build_object(
        'attempt_id',e.id,'title',e.title,'exam_style',e.exam_style,
        'subject',e.subject,'grade',e.grade,'status',e.status,
        'question_count',e.question_count,'difficulty',e.difficulty,
        'score',e.score,'max_score',e.max_score,
        'percentage',case when e.max_score > 0 then round(100.0*e.score/e.max_score,1) else null end,
        'started_at',e.started_at,'submitted_at',e.submitted_at,'graded_at',e.graded_at
      ) order by coalesce(e.graded_at,e.submitted_at,e.started_at) desc)
      from public.exam_attempts e where e.student_id=v_student.id
    ), '[]'::jsonb),
    'exam_feedback', coalesce((
      select jsonb_agg(jsonb_build_object(
        'attempt_id',e.id,'exam_title',e.title,'exam_date',coalesce(e.graded_at,e.submitted_at,e.started_at),
        'position',q.position,'prompt',q.question_snapshot->>'prompt',
        'student_answer',r.student_answer,'marks_awarded',g.marks_awarded,
        'marks',q.marks,'feedback',g.feedback,
        'correct_answer',g.correct_answer_snapshot
      ) order by coalesce(e.graded_at,e.submitted_at,e.started_at) desc,q.position)
      from public.exam_attempts e
      join public.exam_attempt_questions q on q.exam_attempt_id=e.id
      left join public.exam_attempt_responses r on r.exam_attempt_question_id=q.id
      left join public.exam_response_grading g on g.exam_attempt_question_id=q.id
      where e.student_id=v_student.id and e.status='graded'
    ), '[]'::jsonb),
    'mistakes', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id',sm.id,'quiz_title',q.title,'topic',sm.topic,
        'question_prompt',sm.question_prompt,'question_type',sm.question_type,
        'student_answer',sm.student_answer,'correct_answer',sm.correct_answer,
        'explanation',sm.explanation,'occurrence_count',sm.occurrence_count,
        'first_missed_at',sm.first_missed_at,'last_missed_at',sm.last_missed_at,
        'understood_at',sm.understood_at
      ) order by sm.last_missed_at desc)
      from (
        select * from public.student_mistakes
        where student_id=v_student.id
        order by last_missed_at desc
        limit 30
      ) sm
      left join public.quizzes q on q.id=sm.quiz_id
    ), '[]'::jsonb)
  ) into v_result;

  return v_result;
end;
$$;

revoke all on function public.get_teacher_student_detail(uuid) from public, anon;
grant execute on function public.get_teacher_student_detail(uuid) to authenticated;

commit;
