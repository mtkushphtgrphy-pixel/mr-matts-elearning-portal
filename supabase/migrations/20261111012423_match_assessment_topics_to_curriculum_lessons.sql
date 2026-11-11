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
