-- Rebuild stored quiz scores from the immutable first-answer event for each
-- question. This corrects historical attempts without changing the student's
-- latest response or their revision history.
WITH first_answer_rollup AS (
  SELECT
    e.attempt_id,
    COUNT(*) FILTER (WHERE e.is_correct)::integer AS first_correct_count,
    jsonb_object_agg(
      e.question_id::text,
      COALESCE(a.answers -> e.question_id::text, '{}'::jsonb)
        || jsonb_build_object('scoring_correct', e.is_correct)
    ) AS scored_answers
  FROM public.student_question_result_events e
  JOIN public.quiz_attempts a ON a.id = e.attempt_id
  GROUP BY e.attempt_id
)
UPDATE public.quiz_attempts a
SET
  answers = COALESCE(a.answers, '{}'::jsonb) || r.scored_answers,
  correct_count = r.first_correct_count,
  score = r.first_correct_count,
  max_score = COALESCE(a.max_score, a.total_questions)
FROM first_answer_rollup r
WHERE a.id = r.attempt_id;