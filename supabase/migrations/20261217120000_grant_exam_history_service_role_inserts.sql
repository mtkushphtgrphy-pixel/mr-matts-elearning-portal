-- Allow only the server-side service role to persist graded exam answer history.
-- Students retain read-only access through the existing ownership-scoped RLS policies.
GRANT INSERT ON TABLE public.exam_attempt_responses TO service_role;
GRANT INSERT ON TABLE public.exam_response_grading TO service_role;
