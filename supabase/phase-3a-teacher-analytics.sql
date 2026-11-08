-- Mr. Matt's eLearning Portal 2.0
-- Phase 3A: teacher class-performance analytics.
-- Run once in Supabase SQL Editor after the Phase 2 migrations.

begin;

create or replace function public.get_teacher_class_analytics(p_grade smallint default null)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid uuid := auth.uid();
  v_result jsonb;
begin
  if v_uid is null then raise exception 'Authentication required'; end if;
  if not exists (
    select 1 from public.profiles
    where id = v_uid and role::text = 'teacher'
  ) then
    raise exception 'Teacher access required';
  end if;
  if p_grade is not null and p_grade not in (9,11) then
    raise exception 'Grade filter must be 9 or 11';
  end if;

  with student_rows as (
    select
      p.id,
      p.display_name,
      p.username,
      p.grade,
      coalesce(q.quiz_count,0) as quiz_count,
      coalesce(q.quiz_average,0) as quiz_average,
      coalesce(e.exam_count,0) as exam_count,
      coalesce(e.exam_average,0) as exam_average,
      coalesce(m.topic_count,0) as topic_count,
      coalesce(m.mastered_count,0) as mastered_count,
      coalesce(m.mastery_average,0) as mastery_average,
      greatest(q.last_quiz, e.last_exam, m.last_practice) as last_activity
    from public.profiles p
    left join lateral (
      select
        count(*) filter (where a.completed is true) as quiz_count,
        round(avg(100.0 * a.score / nullif(a.max_score,0))
          filter (where a.completed is true and a.max_score > 0),1) as quiz_average,
        max(a.completed_at) filter (where a.completed is true) as last_quiz
      from public.quiz_attempts a
      where a.user_id = p.id
    ) q on true
    left join lateral (
      select
        count(*) as exam_count,
        round(avg(100.0 * a.score / nullif(a.max_score,0)),1) as exam_average,
        max(coalesce(a.graded_at,a.submitted_at,a.started_at)) as last_exam
      from public.exam_attempts a
      where a.student_id = p.id and a.status = 'graded'
    ) e on true
    left join lateral (
      select
        count(*) as topic_count,
        count(*) filter (where t.mastery_percent >= 80) as mastered_count,
        round(avg(t.mastery_percent),1) as mastery_average,
        max(t.last_practised_at) as last_practice
      from public.student_topic_mastery t
      where t.student_id = p.id
    ) m on true
    where p.role::text = 'student'
      and p.grade in (9,11)
      and (p_grade is null or p.grade = p_grade)
  )
  select jsonb_build_object(
    'generated_at', now(),
    'grade_filter', p_grade,
    'summary', jsonb_build_object(
      'student_count', count(*),
      'active_last_30_days', count(*) filter (where last_activity >= now() - interval '30 days'),
      'quiz_completions', coalesce(sum(quiz_count),0),
      'exam_completions', coalesce(sum(exam_count),0),
      'average_quiz_score', coalesce(round(avg(quiz_average) filter (where quiz_count > 0),1),0),
      'average_exam_score', coalesce(round(avg(exam_average) filter (where exam_count > 0),1),0),
      'average_topic_mastery', coalesce(round(avg(mastery_average) filter (where topic_count > 0),1),0),
      'mastered_topics', coalesce(sum(mastered_count),0)
    ),
    'students', coalesce(jsonb_agg(
      jsonb_build_object(
        'id',id,
        'display_name',display_name,
        'username',username,
        'grade',grade,
        'quiz_completions',quiz_count,
        'average_quiz_score',quiz_average,
        'exam_completions',exam_count,
        'average_exam_score',exam_average,
        'topics_tracked',topic_count,
        'mastered_topics',mastered_count,
        'average_topic_mastery',mastery_average,
        'last_activity',last_activity
      ) order by grade, display_name nulls last
    ),'[]'::jsonb)
  ) into v_result
  from student_rows;

  return v_result;
end;
$$;

revoke all on function public.get_teacher_class_analytics(smallint) from public, anon;
grant execute on function public.get_teacher_class_analytics(smallint) to authenticated;

commit;
