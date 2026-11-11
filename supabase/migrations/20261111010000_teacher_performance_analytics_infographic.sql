CREATE OR REPLACE FUNCTION public.get_teacher_class_analytics(p_grade smallint DEFAULT NULL::smallint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_uid uuid := auth.uid();
  v_result jsonb;
begin
  if v_uid is null then raise exception 'Authentication required'; end if;
  if not exists (select 1 from public.profiles where id=v_uid and role::text='teacher') then
    raise exception 'Teacher access required';
  end if;
  if p_grade is not null and p_grade not in (9,11) then
    raise exception 'Grade filter must be 9 or 11';
  end if;

  with student_rows as (
    select p.id,p.display_name,p.username,p.grade,
      coalesce(q.quiz_count,0) quiz_count,
      coalesce(q.teacher_quiz_count,0) teacher_quiz_count,
      coalesce(q.student_quiz_count,0) student_quiz_count,
      q.quiz_average,
      coalesce(e.exam_count,0) exam_count,e.exam_average,
      coalesce(m.topic_count,0) topic_count,
      coalesce(m.mastered_count,0) mastered_count,m.mastery_average,
      greatest(q.last_quiz,e.last_exam,m.last_practice) last_activity
    from public.profiles p
    left join lateral (
      select count(*) filter(where a.completed is true) quiz_count,
        count(*) filter(where a.completed is true and coalesce(z.is_student_generated,false)=false) teacher_quiz_count,
        count(*) filter(where a.completed is true and z.is_student_generated is true) student_quiz_count,
        round(avg(100.0*a.score/nullif(a.max_score,0)) filter(where a.completed is true and a.max_score>0),1) quiz_average,
        max(a.completed_at) filter(where a.completed is true) last_quiz
      from public.quiz_attempts a
      left join public.quizzes z on z.id=coalesce(a.quiz_id,a.content_id)
      where a.user_id=p.id
    ) q on true
    left join lateral (
      select count(*) exam_count,
        round(avg(100.0*a.score/nullif(a.max_score,0)) filter(where a.max_score>0),1) exam_average,
        max(coalesce(a.graded_at,a.submitted_at,a.started_at)) last_exam
      from public.exam_attempts a
      where a.student_id=p.id and a.status='graded'
    ) e on true
    left join lateral (
      select count(*) topic_count,
        count(*) filter(where t.mastery_percent>=80) mastered_count,
        round(avg(t.mastery_percent),1) mastery_average,
        max(t.last_practised_at) last_practice
      from public.student_topic_mastery t where t.student_id=p.id
    ) m on true
    where p.role::text='student' and p.grade in (9,11)
      and (p_grade is null or p.grade=p_grade)
  )
  select jsonb_build_object(
    'generated_at',now(),'grade_filter',p_grade,
    'summary',jsonb_build_object(
      'student_count',count(*),
      'active_last_30_days',count(*) filter(where last_activity>=now()-interval '30 days'),
      'quiz_completions',coalesce(sum(quiz_count),0),
      'teacher_quiz_completions',coalesce(sum(teacher_quiz_count),0),
      'student_quiz_completions',coalesce(sum(student_quiz_count),0),
      'exam_completions',coalesce(sum(exam_count),0),
      'average_quiz_score',(
        select round(avg(100.0*a.score/nullif(a.max_score,0)),1)
        from public.quiz_attempts a
        join public.profiles sp on sp.id=a.user_id
        left join public.quizzes z on z.id=coalesce(a.quiz_id,a.content_id)
        where a.completed is true and a.max_score>0 and sp.role::text='student'
          and sp.grade in (9,11) and (p_grade is null or sp.grade=p_grade)
      ),
      'average_exam_score',(
        select round(avg(100.0*a.score/nullif(a.max_score,0)),1)
        from public.exam_attempts a
        join public.profiles sp on sp.id=a.student_id
        where a.status='graded' and a.max_score>0 and sp.role::text='student'
          and sp.grade in (9,11) and (p_grade is null or sp.grade=p_grade)
      ),
      'average_topic_mastery',coalesce(round(avg(mastery_average) filter(where topic_count>0),1),0),
      'mastered_topics',coalesce(sum(mastered_count),0)
    ),
    'students',coalesce(jsonb_agg(jsonb_build_object(
      'id',id,'display_name',display_name,'username',username,'grade',grade,
      'quiz_completions',quiz_count,'teacher_quiz_completions',teacher_quiz_count,
      'student_quiz_completions',student_quiz_count,'average_quiz_score',quiz_average,
      'exam_completions',exam_count,'average_exam_score',exam_average,
      'topics_tracked',topic_count,'mastered_topics',mastered_count,
      'average_topic_mastery',mastery_average,'last_activity',last_activity
    ) order by grade,display_name nulls last),'[]'::jsonb)
  ) into v_result from student_rows;
  return v_result;
end;
$function$

CREATE OR REPLACE FUNCTION public.get_teacher_student_detail(p_student_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_teacher_id uuid := auth.uid();
  v_student public.profiles%rowtype;
  v_result jsonb;
begin
  if v_teacher_id is null then raise exception 'Authentication required'; end if;
  if not exists(select 1 from public.profiles where id=v_teacher_id and role::text='teacher') then
    raise exception 'Teacher access required';
  end if;
  if p_student_id is null then raise exception 'Choose a student first'; end if;
  select * into v_student from public.profiles
  where id=p_student_id and role::text='student' and grade in (9,11);
  if not found then raise exception 'Student profile not found'; end if;

  select jsonb_build_object(
    'student',jsonb_build_object('id',v_student.id,'display_name',v_student.display_name,
      'username',v_student.username,'grade',v_student.grade,'created_at',v_student.created_at),
    'summary',jsonb_build_object(
      'quiz_completions',(select count(*) from public.quiz_attempts a where a.user_id=v_student.id and a.completed is true),
      'teacher_quiz_completions',(
        select count(*) from public.quiz_attempts a
        left join public.quizzes z on z.id=coalesce(a.quiz_id,a.content_id)
        where a.user_id=v_student.id and a.completed is true and coalesce(z.is_student_generated,false)=false
      ),
      'student_quiz_completions',(
        select count(*) from public.quiz_attempts a
        join public.quizzes z on z.id=coalesce(a.quiz_id,a.content_id)
        where a.user_id=v_student.id and a.completed is true and z.is_student_generated is true
      ),
      'quiz_average',(select round(avg(100.0*a.score/nullif(a.max_score,0)),1)
        from public.quiz_attempts a where a.user_id=v_student.id and a.completed is true and a.max_score>0),
      'exam_completions',(select count(*) from public.exam_attempts e where e.student_id=v_student.id and e.status='graded'),
      'exam_average',(select round(avg(100.0*e.score/nullif(e.max_score,0)),1)
        from public.exam_attempts e where e.student_id=v_student.id and e.status='graded' and e.max_score>0),
      'topics_tracked',(select count(*) from public.student_topic_mastery m where m.student_id=v_student.id),
      'mastered_topics',(select count(*) from public.student_topic_mastery m where m.student_id=v_student.id and m.mastery_percent>=80),
      'topics_needing_support',(select count(*) from public.student_topic_mastery m where m.student_id=v_student.id and m.questions_attempted>0 and m.mastery_percent<60),
      'open_mistakes',(select count(*) from public.student_mistakes sm where sm.student_id=v_student.id and sm.understood_at is null),
      'last_activity',(select max(activity_at) from (
        select a.completed_at activity_at from public.quiz_attempts a where a.user_id=v_student.id and a.completed is true
        union all select coalesce(e.graded_at,e.submitted_at,e.started_at) from public.exam_attempts e where e.student_id=v_student.id
        union all select m.last_practised_at from public.student_topic_mastery m where m.student_id=v_student.id
      ) activity)
    ),
    'topics',coalesce((select jsonb_agg(jsonb_build_object(
      'subject',m.subject,'topic',m.topic,'grade',m.grade,'questions_attempted',m.questions_attempted,
      'questions_correct',m.questions_correct,'mastery_percent',m.mastery_percent,
      'last_practised_at',m.last_practised_at,'mastered_at',m.mastered_at
    ) order by m.mastery_percent asc,m.topic asc) from public.student_topic_mastery m where m.student_id=v_student.id),'[]'::jsonb),
    'quiz_history',coalesce((select jsonb_agg(jsonb_build_object(
      'attempt_id',a.id,'quiz_title',coalesce(z.title,lc.title,'Quiz'),
      'subject',coalesce(z.subject,lc.subject),'grade',coalesce(z.grade,lc.grade),
      'topic',coalesce(z.topic,lc.title),'is_student_generated',coalesce(z.is_student_generated,false),
      'score',a.score,'max_score',a.max_score,
      'percentage',case when a.max_score>0 then round(100.0*a.score/a.max_score,1) else null end,
      'total_questions',a.total_questions,'correct_count',a.correct_count,
      'started_at',a.started_at,'completed_at',a.completed_at
    ) order by a.completed_at desc nulls last)
    from public.quiz_attempts a
    left join public.quizzes z on z.id=coalesce(a.quiz_id,a.content_id)
    left join public.learning_content lc on lc.id=a.content_id
    where a.user_id=v_student.id and a.completed is true),'[]'::jsonb),
    'exam_history',coalesce((select jsonb_agg(jsonb_build_object(
      'attempt_id',e.id,'title',e.title,'exam_style',e.exam_style,'subject',e.subject,'grade',e.grade,
      'status',e.status,'question_count',e.question_count,'difficulty',e.difficulty,
      'score',e.score,'max_score',e.max_score,
      'percentage',case when e.max_score>0 then round(100.0*e.score/e.max_score,1) else null end,
      'started_at',e.started_at,'submitted_at',e.submitted_at,'graded_at',e.graded_at
    ) order by coalesce(e.graded_at,e.submitted_at,e.started_at) desc)
    from public.exam_attempts e where e.student_id=v_student.id),'[]'::jsonb),
    'exam_feedback',coalesce((select jsonb_agg(jsonb_build_object(
      'attempt_id',e.id,'exam_title',e.title,'exam_date',coalesce(e.graded_at,e.submitted_at,e.started_at),
      'position',q.position,'prompt',q.question_snapshot->>'prompt','topic',q.question_snapshot->>'topic',
      'student_answer',r.student_answer,'marks_awarded',g.marks_awarded,'marks',q.marks,
      'feedback',g.feedback,'correct_answer',g.correct_answer_snapshot,
      'is_incorrect',coalesce(g.marks_awarded,0)<coalesce(q.marks,0)
    ) order by coalesce(e.graded_at,e.submitted_at,e.started_at) desc,q.position)
    from public.exam_attempts e
    join public.exam_attempt_questions q on q.exam_attempt_id=e.id
    left join public.exam_attempt_responses r on r.exam_attempt_question_id=q.id
    left join public.exam_response_grading g on g.exam_attempt_question_id=q.id
    where e.student_id=v_student.id and e.status='graded'),'[]'::jsonb),
    'mistakes',coalesce((select jsonb_agg(jsonb_build_object(
      'id',sm.id,'quiz_title',z.title,'topic',sm.topic,'question_prompt',sm.question_prompt,
      'question_type',sm.question_type,'student_answer',sm.student_answer,'correct_answer',sm.correct_answer,
      'explanation',sm.explanation,'occurrence_count',sm.occurrence_count,
      'first_missed_at',sm.first_missed_at,'last_missed_at',sm.last_missed_at,'understood_at',sm.understood_at
    ) order by sm.last_missed_at desc)
    from (select * from public.student_mistakes where student_id=v_student.id order by last_missed_at desc limit 30) sm
    left join public.quizzes z on z.id=sm.quiz_id),'[]'::jsonb)
  ) into v_result;
  return v_result;
end;
$function$
