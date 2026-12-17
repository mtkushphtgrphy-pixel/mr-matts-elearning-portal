-- Link uploaded HTML exam submissions to the portal's existing assessment history.
begin;
alter table public.html_exam_submissions
  add column if not exists assessment_attempt_id uuid
  references public.exam_attempts(id) on delete set null;
create unique index if not exists html_exam_submissions_assessment_attempt_uidx
  on public.html_exam_submissions(assessment_attempt_id)
  where assessment_attempt_id is not null;
commit;
