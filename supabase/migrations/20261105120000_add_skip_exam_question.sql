-- Allow exam simulation questions to be stored in the shared Need to Review notebook.
-- Quiz-specific identifiers are NULL for exam questions; the snapshot is retained as text/JSON.
ALTER TABLE public.student_mistakes
  ALTER COLUMN quiz_id DROP NOT NULL,
  ALTER COLUMN question_id DROP NOT NULL;

CREATE OR REPLACE FUNCTION public.skip_exam_question(
  p_exam_attempt_id uuid,
  p_exam_question_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_student_id uuid;
  v_attempt_subject text;
  v_snapshot jsonb;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Authentication required';
  END IF;

  SELECT student_id, subject
    INTO v_student_id, v_attempt_subject
  FROM public.exam_attempts
  WHERE id = p_exam_attempt_id
    AND student_id = auth.uid()
    AND status = 'in_progress'
  FOR UPDATE;

  IF v_student_id IS NULL THEN
    RAISE EXCEPTION 'Exam attempt not found or no longer active';
  END IF;

  SELECT question_snapshot
    INTO v_snapshot
  FROM public.exam_attempt_questions
  WHERE id = p_exam_question_id
    AND exam_attempt_id = p_exam_attempt_id;

  IF v_snapshot IS NULL THEN
    RAISE EXCEPTION 'Question does not belong to this exam attempt';
  END IF;

  -- Keep the response in the exam record so it is preserved when the student resumes.
  PERFORM public.save_exam_response(
    p_exam_attempt_id,
    p_exam_question_id,
    'I don''t know'
  );

  INSERT INTO public.student_mistakes (
    student_id, quiz_id, question_id, question_prompt, question_type,
    question_options, topic, student_answer, correct_answer, explanation,
    occurrence_count, first_missed_at, last_missed_at
  ) VALUES (
    v_student_id,
    NULL,
    NULL,
    COALESCE(v_snapshot->>'prompt', 'Exam simulation question'),
    'exam_simulation',
    COALESCE(v_snapshot->'options', '[]'::jsonb),
    COALESCE(v_snapshot->>'topic', v_attempt_subject, 'Exam simulation'),
    'I don''t know',
    COALESCE(
      v_snapshot->>'correct_answer',
      v_snapshot->>'answer',
      v_snapshot->>'model_answer',
      v_snapshot->>'mark_scheme',
      'Refer to your teacher''s marking scheme.'
    ),
    COALESCE(
      v_snapshot->>'explanation',
      v_snapshot->>'marking_guidance',
      v_snapshot->>'mark_scheme',
      'Review the question and the relevant lesson notes.'
    ),
    1,
    now(),
    now()
  );

  RETURN jsonb_build_object('saved_to_mistakes', true);
END;
$$;

REVOKE ALL ON FUNCTION public.skip_exam_question(uuid, uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.skip_exam_question(uuid, uuid) TO authenticated;
