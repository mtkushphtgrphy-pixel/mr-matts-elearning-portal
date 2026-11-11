create or replace function public.get_teacher_student_lesson_mastery(p_student_id uuid)
returns jsonb language plpgsql security definer set search_path=public as $$
declare v_teacher_id uuid:=auth.uid(); v_grade smallint; v_result jsonb;
begin
  if v_teacher_id is null then raise exception 'Authentication required'; end if;
  if not exists(select 1 from public.profiles where id=v_teacher_id and role::text='teacher') then raise exception 'Teacher access required'; end if;
  select grade into v_grade from public.profiles where id=p_student_id and role::text='student' and grade in (9,11);
  if not found then raise exception 'Student profile not found'; end if;
  with lesson_resources as (
    select r.grade,r.subject,max(r.curriculum_unit_number) curriculum_unit_number,
      max(r.curriculum_unit_title) curriculum_unit_title,max(r.curriculum_lesson_number) curriculum_lesson_number,
      max(r.curriculum_lesson_title) curriculum_lesson_title,r.curriculum_lesson_key,
      min(r.created_at) first_published_at,max(r.created_at) last_resource_at,
      count(*)::integer resource_count,array_agg(distinct r.resource_type order by r.resource_type) resource_types
    from public.resources r
    where r.published is true and r.grade=v_grade and r.curriculum_lesson_key is not null
      and r.resource_type in ('presentation','notes','video')
    group by r.grade,r.subject,r.curriculum_lesson_key
  ), lessons as (
    select lr.*,coalesce(m.questions_attempted,0)::integer questions_attempted,
      coalesce(m.questions_correct,0)::integer questions_correct,
      case when coalesce(m.questions_attempted,0)>0 then round(100.0*m.questions_correct/nullif(m.questions_attempted,0),1) else null end mastery_percent,
      m.last_practised_at,m.mastered_at
    from lesson_resources lr
    left join lateral (
      select sum(t.questions_attempted)::integer questions_attempted,sum(t.questions_correct)::integer questions_correct,
        max(t.last_practised_at) last_practised_at,max(t.mastered_at) mastered_at
      from public.student_topic_mastery t
      where t.student_id=p_student_id and t.grade=lr.grade and lower(btrim(t.subject))=lower(btrim(lr.subject))
        and (
          regexp_replace(lower(btrim(t.topic)),'[^a-z0-9]+','','g')=regexp_replace(lower(btrim(coalesce(lr.curriculum_lesson_title,''))),'[^a-z0-9]+','','g')
          or (
            lr.curriculum_unit_number is not null
            and t.topic ~* ('(unit|u)[[:space:]]*'||lr.curriculum_unit_number||'([^0-9]|$)')
            and t.topic ~* ('(l|lesson|q)[[:space:]]*'||lr.curriculum_lesson_number::text||'([^0-9]|$)')
          )
          or (
            lr.curriculum_unit_number is null and lr.curriculum_unit_title is not null
            and lower(t.topic) like '%'||lower(lr.curriculum_unit_title)||'%'
            and t.topic ~* ('(l|lesson|q)[[:space:]]*'||lr.curriculum_lesson_number::text||'([^0-9]|$)')
          )
        )
    ) m on true
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'grade',grade,'subject',subject,'unit_number',curriculum_unit_number,
    'unit_title',coalesce(curriculum_unit_title,'Unit '||coalesce(curriculum_unit_number,'—')),
    'lesson_number',curriculum_lesson_number,'lesson_title',coalesce(curriculum_lesson_title,'Lesson '||curriculum_lesson_number),
    'lesson_key',curriculum_lesson_key,'resource_count',resource_count,'resource_types',resource_types,
    'questions_attempted',questions_attempted,'questions_correct',questions_correct,
    'mastery_percent',mastery_percent,'assessed',questions_attempted>0,
    'last_practised_at',last_practised_at,'mastered_at',mastered_at
  ) order by coalesce(curriculum_unit_number,'999'),curriculum_unit_title,curriculum_lesson_number),'[]'::jsonb)
  into v_result from lessons;
  return v_result;
end; $$;
revoke all on function public.get_teacher_student_lesson_mastery(uuid) from public,anon;
grant execute on function public.get_teacher_student_lesson_mastery(uuid) to authenticated;

create or replace function public.get_teacher_class_analytics(p_grade smallint default null::smallint)
returns jsonb language plpgsql security definer set search_path=public as $function$
declare v_uid uuid:=auth.uid(); v_result jsonb;
begin
  if v_uid is null then raise exception 'Authentication required'; end if;
  if not exists(select 1 from public.profiles where id=v_uid and role::text='teacher') then raise exception 'Teacher access required'; end if;
  if p_grade is not null and p_grade not in (9,11) then raise exception 'Grade filter must be 9 or 11'; end if;
  with student_rows as (
    select p.id,p.display_name,p.username,p.grade,
      coalesce(q.quiz_count,0) quiz_count,coalesce(q.teacher_quiz_count,0) teacher_quiz_count,
      coalesce(q.student_quiz_count,0) student_quiz_count,q.quiz_average,
      coalesce(e.exam_count,0) exam_count,e.exam_average,
      coalesce(m.topic_count,0) topic_count,coalesce(m.mastered_count,0) mastered_count,m.mastery_average,
      greatest(q.last_quiz,e.last_exam,m.last_practice) last_activity
    from public.profiles p
    left join lateral (
      select count(*) filter(where a.completed is true) quiz_count,
        count(*) filter(where a.completed is true and coalesce(z.is_student_generated,false)=false) teacher_quiz_count,
        count(*) filter(where a.completed is true and z.is_student_generated is true) student_quiz_count,
        round(avg(100.0*a.score/nullif(a.max_score,0)) filter(where a.completed is true and a.max_score>0),1) quiz_average,
        max(a.completed_at) filter(where a.completed is true) last_quiz
      from public.quiz_attempts a left join public.quizzes z on z.id=coalesce(a.quiz_id,a.content_id) where a.user_id=p.id
    ) q on true
    left join lateral (
      select count(*) exam_count,round(avg(100.0*a.score/nullif(a.max_score,0)) filter(where a.max_score>0),1) exam_average,
        max(coalesce(a.graded_at,a.submitted_at,a.started_at)) last_exam
      from public.exam_attempts a where a.student_id=p.id and a.status='graded'
    ) e on true
    left join lateral (
      with lesson_catalog as (
        select r.grade,r.subject,r.curriculum_unit_number,r.curriculum_unit_title,r.curriculum_lesson_number,
          max(r.curriculum_lesson_title) lesson_title,r.curriculum_lesson_key
        from public.resources r where r.published is true and r.grade=p.grade and r.curriculum_lesson_key is not null
          and r.resource_type in ('presentation','notes','video')
        group by r.grade,r.subject,r.curriculum_unit_number,r.curriculum_unit_title,r.curriculum_lesson_number,r.curriculum_lesson_key
      ), lesson_scores as (
        select l.curriculum_lesson_key,coalesce(sum(t.questions_attempted),0)::integer questions_attempted,
          coalesce(sum(t.questions_correct),0)::integer questions_correct,max(t.last_practised_at) last_practised_at
        from lesson_catalog l
        left join public.student_topic_mastery t on t.student_id=p.id and t.grade=l.grade
          and lower(btrim(t.subject))=lower(btrim(l.subject))
          and (
            regexp_replace(lower(btrim(t.topic)),'[^a-z0-9]+','','g')=regexp_replace(lower(btrim(coalesce(l.lesson_title,''))),'[^a-z0-9]+','','g')
            or (
              l.curriculum_unit_number is not null
              and t.topic ~* ('(unit|u)[[:space:]]*'||l.curriculum_unit_number||'([^0-9]|$)')
              and t.topic ~* ('(l|lesson|q)[[:space:]]*'||l.curriculum_lesson_number::text||'([^0-9]|$)')
            )
            or (
              l.curriculum_unit_number is null and l.curriculum_unit_title is not null
              and lower(t.topic) like '%'||lower(l.curriculum_unit_title)||'%'
              and t.topic ~* ('(l|lesson|q)[[:space:]]*'||l.curriculum_lesson_number::text||'([^0-9]|$)')
            )
          )
        group by l.curriculum_lesson_key
      )
      select count(*) topic_count,
        count(*) filter(where questions_attempted>0 and 100.0*questions_correct/nullif(questions_attempted,0)>=80) mastered_count,
        round(avg(100.0*questions_correct/nullif(questions_attempted,0)) filter(where questions_attempted>0),1) mastery_average,
        max(last_practised_at) last_practice from lesson_scores
    ) m on true
    where p.role::text='student' and p.grade in (9,11) and (p_grade is null or p.grade=p_grade)
  )
  select jsonb_build_object('generated_at',now(),'grade_filter',p_grade,
    'summary',jsonb_build_object(
      'student_count',count(*),'active_last_30_days',count(*) filter(where last_activity>=now()-interval '30 days'),
      'quiz_completions',coalesce(sum(quiz_count),0),'teacher_quiz_completions',coalesce(sum(teacher_quiz_count),0),
      'student_quiz_completions',coalesce(sum(student_quiz_count),0),'exam_completions',coalesce(sum(exam_count),0),
      'average_quiz_score',(select round(avg(100.0*a.score/nullif(a.max_score,0)),1) from public.quiz_attempts a
        join public.profiles sp on sp.id=a.user_id left join public.quizzes z on z.id=coalesce(a.quiz_id,a.content_id)
        where a.completed is true and a.max_score>0 and sp.role::text='student' and sp.grade in (9,11) and (p_grade is null or sp.grade=p_grade)),
      'average_exam_score',(select round(avg(100.0*a.score/nullif(a.max_score,0)),1) from public.exam_attempts a
        join public.profiles sp on sp.id=a.student_id where a.status='graded' and a.max_score>0 and sp.role::text='student'
        and sp.grade in (9,11) and (p_grade is null or sp.grade=p_grade)),
      'average_topic_mastery',round(avg(mastery_average) filter(where mastery_average is not null),1),
      'mastered_topics',coalesce(sum(mastered_count),0)),
    'students',coalesce(jsonb_agg(jsonb_build_object(
      'id',id,'display_name',display_name,'username',username,'grade',grade,'quiz_completions',quiz_count,
      'teacher_quiz_completions',teacher_quiz_count,'student_quiz_completions',student_quiz_count,
      'average_quiz_score',quiz_average,'exam_completions',exam_count,'average_exam_score',exam_average,
      'topics_tracked',topic_count,'mastered_topics',mastered_count,'average_topic_mastery',mastery_average,'last_activity',last_activity
    ) order by grade,display_name nulls last),'[]'::jsonb)) into v_result from student_rows;
  return v_result;
end; $function$;