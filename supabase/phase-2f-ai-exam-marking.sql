-- Mr. Matt's eLearning Portal 2.0
-- Phase 2F: trusted AI partial-credit marking for submitted exam simulations.
-- Run after Phase 2B and Phase 2E. Does not replace existing migrations.

begin;

create or replace function public.record_exam_ai_grade(
  p_student_id uuid,
  p_exam_attempt_id uuid,
  p_exam_attempt_question_id uuid,
  p_marks_awarded numeric,
  p_feedback text,
  p_correct_answer text
)
returns boolean
language plpgsql
security definer
set search_path = public
as $$
declare
  v_attempt public.exam_attempts%rowtype;
  v_question public.exam_attempt_questions%rowtype;
  v_marks numeric(6,2);
begin
  if p_student_id is null or p_exam_attempt_id is null or p_exam_attempt_question_id is null then
    raise exception 'Missing student, exam, or question.';
  end if;

  select * into v_attempt
  from public.exam_attempts
  where id = p_exam_attempt_id and student_id = p_student_id
  for update;

  if not found then raise exception 'Exam attempt not found for this student.'; end if;
  if v_attempt.status <> 'graded' then raise exception 'The exam must be submitted before AI marking.'; end if;

  select * into v_question
  from public.exam_attempt_questions
  where id = p_exam_attempt_question_id and exam_attempt_id = p_exam_attempt_id;

  if not found then raise exception 'Question does not belong to this exam.'; end if;

  v_marks := greatest(0, least(coalesce(p_marks_awarded, 0), v_question.marks));

  update public.exam_response_grading
  set is_correct = (v_marks >= v_question.marks),
      marks_awarded = v_marks,
      feedback = left(coalesce(nullif(trim(p_feedback), ''), 'Review the marking points for this answer.'), 2000),
      correct_answer_snapshot = left(coalesce(p_correct_answer, ''), 5000),
      graded_at = now()
  where exam_attempt_question_id = p_exam_attempt_question_id;

  if not found then
    insert into public.exam_response_grading
      (exam_attempt_question_id, is_correct, marks_awarded, feedback, correct_answer_snapshot, graded_at)
    values
      (p_exam_attempt_question_id, v_marks >= v_question.marks, v_marks,
       left(coalesce(nullif(trim(p_feedback), ''), 'Review the marking points for this answer.'), 2000),
       left(coalesce(p_correct_answer, ''), 5000), now());
  end if;

  update public.exam_attempts
  set score = coalesce((
        select sum(coalesce(g.marks_awarded, 0))
        from public.exam_attempt_questions q
        left join public.exam_response_grading g on g.exam_attempt_question_id = q.id
        where q.exam_attempt_id = p_exam_attempt_id
      ), 0),
      updated_at = now()
  where id = p_exam_attempt_id;

  return true;
end;
$$;

grant select on table public.exam_attempts, public.exam_attempt_questions,\n  public.exam_attempt_responses, public.exam_response_grading to service_role;\n\nrevoke all on function public.record_exam_ai_grade(uuid,uuid,uuid,numeric,text,text) from public, anon, authenticated;
grant execute on function public.record_exam_ai_grade(uuid,uuid,uuid,numeric,text,text) to service_role;

commit;
