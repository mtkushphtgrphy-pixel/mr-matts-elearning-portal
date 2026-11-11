do $$
declare
  v_definition text;
begin
  select pg_get_functiondef('public.get_teacher_student_detail(uuid)'::regprocedure)
    into v_definition;

  if position(
    '''topics_tracked'',(select count(*) from public.student_topic_mastery m where m.student_id=v_student.id)'
    in v_definition
  ) = 0 then
    raise exception 'Expected topics_tracked expression not found; refusing to patch';
  end if;

  if position(
    '''mastered_topics'',(select count(*) from public.student_topic_mastery m where m.student_id=v_student.id and m.mastery_percent>=80)'
    in v_definition
  ) = 0 then
    raise exception 'Expected mastered_topics expression not found; refusing to patch';
  end if;

  v_definition := replace(
    v_definition,
    '''topics_tracked'',(select count(*) from public.student_topic_mastery m where m.student_id=v_student.id)',
    '''topics_tracked'',(select count(*) from jsonb_array_elements(public.get_teacher_student_lesson_mastery(v_student.id)))'
  );

  v_definition := replace(
    v_definition,
    '''mastered_topics'',(select count(*) from public.student_topic_mastery m where m.student_id=v_student.id and m.mastery_percent>=80)',
    '''mastered_topics'',(select count(*) from jsonb_array_elements(public.get_teacher_student_lesson_mastery(v_student.id)) lesson where coalesce((lesson->>''assessed'')::boolean,false) and nullif(lesson->>''mastery_percent'','''')::numeric>=80)'
  );

  v_definition := replace(
    v_definition,
    '''topics_needing_support'',(select count(*) from public.student_topic_mastery m where m.student_id=v_student.id and m.questions_attempted>0 and m.mastery_percent<60)',
    '''topics_needing_support'',(select count(*) from jsonb_array_elements(public.get_teacher_student_lesson_mastery(v_student.id)) lesson where coalesce((lesson->>''assessed'')::boolean,false) and nullif(lesson->>''mastery_percent'','''')::numeric<60)'
  );

  execute v_definition;
end
$$;