-- Fix the student profile RPC where quizzes.subject is text but
-- learning_content.subject uses the subject_code enum.
do $$
declare
  v_definition text;
begin
  select pg_get_functiondef('public.get_teacher_student_detail(uuid)'::regprocedure)
    into v_definition;

  if position('coalesce(z.subject,lc.subject)' in v_definition) = 0 then
    raise exception 'Expected subject COALESCE expression was not found; refusing to apply an unverified patch';
  end if;

  v_definition := replace(
    v_definition,
    'coalesce(z.subject,lc.subject)',
    'coalesce(z.subject,lc.subject::text)'
  );

  execute v_definition;
end
$$;
