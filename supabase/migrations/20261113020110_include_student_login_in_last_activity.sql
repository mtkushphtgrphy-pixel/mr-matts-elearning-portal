DO $migration$
DECLARE
  v_definition text;
BEGIN
  v_definition := pg_get_functiondef('public.get_teacher_class_analytics(smallint)'::regprocedure);
  IF position('greatest(q.last_quiz,e.last_exam,m.last_practice) last_activity' in v_definition) = 0 THEN
    RAISE EXCEPTION 'Expected last_activity expression was not found; migration aborted';
  END IF;
  v_definition := replace(
    v_definition,
    'greatest(q.last_quiz,e.last_exam,m.last_practice) last_activity',
    'greatest(q.last_quiz,e.last_exam,m.last_practice,(select u.last_sign_in_at from auth.users u where u.id=p.id)) last_activity'
  );
  EXECUTE v_definition;
END
$migration$;
