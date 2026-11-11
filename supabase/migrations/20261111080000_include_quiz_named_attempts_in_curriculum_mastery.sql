DO $migration$
DECLARE v_def text; v_marker text; v_insert text;
BEGIN
  v_def := pg_get_functiondef('public.get_teacher_student_lesson_mastery(uuid)'::regprocedure);
  v_marker := E'\n        )\n    ) m on true';
  v_insert := E'\n          or (\n            lr.curriculum_unit_number is not null\n            and t.topic ~* (''quiz[[:space:]]*''||lr.curriculum_lesson_number::text||''([^0-9]|$)'')\n            and (select count(distinct r2.curriculum_unit_number)=1 from public.resources r2\n              where r2.published is true and r2.grade=lr.grade\n                and lower(btrim(r2.subject))=lower(btrim(lr.subject))\n                and r2.curriculum_lesson_key is not null\n                and r2.resource_type in (''presentation'',''notes'',''video''))\n          )\n        )\n    ) m on true';
  IF position(v_marker in v_def)=0 THEN RAISE EXCEPTION 'Student lesson mastery insertion point not found'; END IF;
  v_def := replace(v_def,v_marker,v_insert);
  EXECUTE v_def;

  v_def := pg_get_functiondef('public.get_teacher_class_analytics(smallint)'::regprocedure);
  v_marker := E'\n          )\n        group by l.curriculum_lesson_key';
  v_insert := E'\n            or (\n              l.curriculum_unit_number is not null\n              and t.topic ~* (''quiz[[:space:]]*''||l.curriculum_lesson_number::text||''([^0-9]|$)'')\n              and (select count(distinct r2.curriculum_unit_number)=1 from public.resources r2\n                where r2.published is true and r2.grade=l.grade\n                  and lower(btrim(r2.subject))=lower(btrim(l.subject))\n                  and r2.curriculum_lesson_key is not null\n                  and r2.resource_type in (''presentation'',''notes'',''video''))\n            )\n          )\n        group by l.curriculum_lesson_key';
  IF position(v_marker in v_def)=0 THEN RAISE EXCEPTION 'Class analytics insertion point not found'; END IF;
  v_def := replace(v_def,v_marker,v_insert);
  EXECUTE v_def;
END
$migration$;