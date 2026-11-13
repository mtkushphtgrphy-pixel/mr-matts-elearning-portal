CREATE OR REPLACE FUNCTION public.get_teacher_student_activity_days(p_student_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_teacher_id uuid := auth.uid();
  v_result jsonb;
BEGIN
  IF v_teacher_id IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF NOT EXISTS (SELECT 1 FROM public.profiles WHERE id=v_teacher_id AND role::text='teacher') THEN
    RAISE EXCEPTION 'Teacher access required';
  END IF;
  IF p_student_id IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.profiles WHERE id=p_student_id AND role::text='student' AND grade IN (9,11)
  ) THEN RAISE EXCEPTION 'Student profile not found'; END IF;

  WITH events AS (
    SELECT sa.created_at AS activity_at,
      CASE sa.activity_type
        WHEN 'presentation_opened' THEN 'Presentation opened'
        WHEN 'quiz_completed' THEN 'Quiz completed'
        ELSE replace(initcap(sa.activity_type),'_',' ')
      END AS activity_type
    FROM public.student_activity sa
    WHERE coalesce(sa.student_id,sa.user_id)=p_student_id
      AND sa.activity_type IN ('presentation_opened','quiz_completed')
    UNION ALL
    SELECT coalesce(a.completed_at,a.submitted_at,a.started_at),
      CASE WHEN coalesce(z.is_student_generated,false) THEN 'Student-created quiz' ELSE 'Practice quiz' END
    FROM public.quiz_attempts a
    LEFT JOIN public.quizzes z ON z.id=coalesce(a.quiz_id,a.content_id)
    WHERE coalesce(a.user_id,a.student_id)=p_student_id
      AND coalesce(a.completed_at,a.submitted_at,a.started_at) IS NOT NULL
    UNION ALL
    SELECT coalesce(e.submitted_at,e.started_at,e.created_at),'Exam simulation'
    FROM public.exam_attempts e
    WHERE e.student_id=p_student_id AND coalesce(e.submitted_at,e.started_at,e.created_at) IS NOT NULL
    UNION ALL
    SELECT coalesce(fr.last_marked_at,fr.updated_at,fr.created_at),'Flashcard review'
    FROM public.student_flashcard_reviews fr WHERE fr.student_id=p_student_id
    UNION ALL
    SELECT cp.updated_at,'Learning content progress'
    FROM public.content_progress cp WHERE cp.student_id=p_student_id AND cp.updated_at IS NOT NULL
    UNION ALL
    SELECT tm.last_practised_at,'Topic practice'
    FROM public.student_topic_mastery tm WHERE tm.student_id=p_student_id AND tm.last_practised_at IS NOT NULL
  ), daily AS (
    SELECT (activity_at AT TIME ZONE 'Asia/Phnom_Penh')::date AS activity_day,
      count(*)::integer AS activity_count,max(activity_at) AS last_activity_at,
      array_agg(DISTINCT activity_type ORDER BY activity_type) AS activity_types
    FROM events WHERE activity_at IS NOT NULL
    GROUP BY (activity_at AT TIME ZONE 'Asia/Phnom_Penh')::date
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object(
    'activity_day',activity_day,'activity_count',activity_count,
    'last_activity_at',last_activity_at,'activity_types',activity_types
  ) ORDER BY activity_day DESC),'[]'::jsonb)
  INTO v_result FROM daily;
  RETURN v_result;
END;
$function$;
REVOKE ALL ON FUNCTION public.get_teacher_student_activity_days(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_teacher_student_activity_days(uuid) TO authenticated;