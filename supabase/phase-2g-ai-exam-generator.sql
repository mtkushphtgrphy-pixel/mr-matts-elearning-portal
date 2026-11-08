-- Phase 2G: AI-generated IGCSE / IB examination papers
-- Run once in Supabase SQL Editor after Phase 2B and Phase 2F.
begin;
alter table public.exam_attempt_questions alter column question_id drop not null;
alter table public.exam_attempts add column if not exists generation_source text not null default 'question_bank';
create table if not exists public.generated_exam_question_keys (
  exam_attempt_question_id uuid primary key references public.exam_attempt_questions(id) on delete cascade,
  answer_key jsonb not null, created_at timestamptz not null default now()
);
alter table public.generated_exam_question_keys enable row level security;
revoke all on public.generated_exam_question_keys from anon, authenticated;
grant select, insert, update, delete on public.generated_exam_question_keys to service_role;
grant select, insert, update, delete on public.exam_attempts, public.exam_attempt_questions to service_role;
grant select on public.profiles, public.exam_attempt_responses, public.exam_response_grading to service_role;

create or replace function public.submit_generated_exam_simulation(p_exam_attempt_id uuid)
returns jsonb language plpgsql security definer set search_path=public as $$
declare
 v_attempt public.exam_attempts%rowtype; v_row record; v_answer text; v_expected text;
 v_expected_display text; v_is_objective boolean; v_is_correct boolean; v_marks numeric(6,2);
 v_score numeric(8,2):=0; v_max_score numeric(8,2):=0; v_results jsonb:='[]'::jsonb;
 v_questions_total integer:=0; v_correct_total integer:=0;
begin
 if auth.uid() is null then raise exception 'Authentication required'; end if;
 select * into v_attempt from public.exam_attempts where id=p_exam_attempt_id and student_id=auth.uid() for update;
 if not found then raise exception 'Exam attempt not found'; end if;
 if v_attempt.generation_source <> 'ai' then raise exception 'This is not an AI-generated examination.'; end if;
 if v_attempt.status='graded' then return jsonb_build_object('status','graded','score',v_attempt.score,'max_score',v_attempt.max_score,
  'percentage',case when coalesce(v_attempt.max_score,0)>0 then round(v_attempt.score/v_attempt.max_score*100,1) else 0 end); end if;
 if v_attempt.status <> 'in_progress' then raise exception 'This examination has already been submitted.'; end if;
 for v_row in
  select q.id,q.position,q.marks,q.question_snapshot,coalesce(r.student_answer,'') student_answer,k.answer_key
  from public.exam_attempt_questions q
  left join public.exam_attempt_responses r on r.exam_attempt_question_id=q.id
  join public.generated_exam_question_keys k on k.exam_attempt_question_id=q.id
  where q.exam_attempt_id=p_exam_attempt_id order by q.position
 loop
  v_questions_total:=v_questions_total+1; v_answer:=trim(v_row.student_answer);
  v_expected:=coalesce(v_row.answer_key->>'answer_value',v_row.answer_key->>'answer','');
  v_expected_display:=coalesce(v_row.answer_key->>'answer','');
  v_is_objective:=lower(coalesce(v_row.question_snapshot->>'question_type',''))='mcq';
  v_is_correct:=false; v_marks:=0;
  if v_is_objective then
   v_is_correct:=public.normalize_practice_answer(v_answer)=public.normalize_practice_answer(v_expected);
   if v_is_correct then v_marks:=v_row.marks; v_correct_total:=v_correct_total+1; end if;
   insert into public.exam_response_grading (exam_attempt_question_id,is_correct,marks_awarded,feedback,correct_answer_snapshot,graded_at)
   values (v_row.id,v_is_correct,v_marks,case when v_is_correct then 'Your selected answer matches the marking key.' else coalesce(v_row.answer_key->>'explanation','Review the relevant topic and try again.') end,v_expected_display,now())
   on conflict (exam_attempt_question_id) do update set is_correct=excluded.is_correct,marks_awarded=excluded.marks_awarded,feedback=excluded.feedback,correct_answer_snapshot=excluded.correct_answer_snapshot,graded_at=now();
  else
   insert into public.exam_response_grading (exam_attempt_question_id,is_correct,marks_awarded,feedback,correct_answer_snapshot,graded_at)
   values (v_row.id,false,0,'Written response awaiting examiner marking.',v_expected_display,now())
   on conflict (exam_attempt_question_id) do nothing;
  end if;
  v_score:=v_score+v_marks; v_max_score:=v_max_score+v_row.marks;
  v_results:=v_results||jsonb_build_array(jsonb_build_object('position',v_row.position,'prompt',v_row.question_snapshot->>'prompt','student_answer',v_answer,'correct_answer',v_expected_display,'correct',v_is_correct,'marks_awarded',v_marks,'marks',v_row.marks,'feedback',case when v_is_objective then case when v_is_correct then 'Your selected answer matches the marking key.' else coalesce(v_row.answer_key->>'explanation','Review the relevant topic and try again.') end else 'Written response awaiting examiner marking.' end));
 end loop;
 if v_questions_total<>v_attempt.question_count then raise exception 'The generated examination is incomplete. Please contact your teacher.'; end if;
 update public.exam_attempts set status='graded',submitted_at=now(),graded_at=now(),score=v_score,max_score=v_max_score,updated_at=now() where id=p_exam_attempt_id;
 return jsonb_build_object('status','graded','score',v_score,'max_score',v_max_score,'percentage',case when v_max_score>0 then round(v_score/v_max_score*100,1) else 0 end,'correct_count',v_correct_total,'question_count',v_questions_total,'results',v_results);
end; $$;
revoke all on function public.submit_generated_exam_simulation(uuid) from public,anon;
grant execute on function public.submit_generated_exam_simulation(uuid) to authenticated;
grant select,insert,update,delete on public.generated_exam_question_keys to service_role;
commit;
