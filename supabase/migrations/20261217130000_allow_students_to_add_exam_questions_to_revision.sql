-- Students may save questions from their own completed exam attempts to My Revision.
-- The ownership check prevents inserting a review against another student's attempt.
GRANT INSERT ON TABLE public.student_exam_reviews TO authenticated;

DROP POLICY IF EXISTS "Students add their own exam questions to revision"
ON public.student_exam_reviews;

CREATE POLICY "Students add their own exam questions to revision"
ON public.student_exam_reviews
FOR INSERT
TO authenticated
WITH CHECK (
  student_id = (SELECT auth.uid())
  AND EXISTS (
    SELECT 1
    FROM public.exam_attempt_questions q
    JOIN public.exam_attempts a ON a.id = q.exam_attempt_id
    WHERE q.id = student_exam_reviews.exam_attempt_question_id
      AND q.exam_attempt_id = student_exam_reviews.exam_attempt_id
      AND a.student_id = (SELECT auth.uid())
  )
);
