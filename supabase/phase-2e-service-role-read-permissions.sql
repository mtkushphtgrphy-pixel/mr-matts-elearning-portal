-- Repair server-side AI grader read permissions.
-- The Cloudflare Pages Function authenticates students separately, then uses
-- the Supabase service_role key to read only the records needed for marking.
-- This does not grant students direct access to quiz attempts or answer keys.

begin;

grant select on table
  public.quiz_attempts,
  public.quizzes,
  public.quiz_questions,
  public.quiz_answer_keys,
  public.profiles
to service_role;

grant execute on function public.record_ai_practice_result(
  uuid, uuid, uuid, text, boolean, text
) to service_role;

commit;
