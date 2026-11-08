-- Mr. Matt's eLearning Portal
-- Quiz question table privileges and Row Level Security policies.
-- Run this complete script in Supabase SQL Editor.

grant select, insert, update, delete
on table public.quiz_questions
to authenticated;

alter table public.quiz_questions enable row level security;

drop policy if exists "Teachers manage their quiz questions" on public.quiz_questions;
create policy "Teachers manage their quiz questions"
on public.quiz_questions
for all
to authenticated
using (
  public.current_user_role() = 'teacher'
  and exists (
    select 1 from public.quizzes q
    where q.id = quiz_questions.quiz_id
      and q.created_by = auth.uid()
  )
)
with check (
  public.current_user_role() = 'teacher'
  and exists (
    select 1 from public.quizzes q
    where q.id = quiz_questions.quiz_id
      and q.created_by = auth.uid()
  )
);

drop policy if exists "Students read published grade-matched quiz questions" on public.quiz_questions;
create policy "Students read published grade-matched quiz questions"
on public.quiz_questions
for select
to authenticated
using (
  public.current_user_role() = 'student'
  and exists (
    select 1
    from public.quizzes q
    join public.learning_content lc on lc.id = q.id
    where q.id = quiz_questions.quiz_id
      and q.published = true
      and lc.published = true
      and lc.grade = public.current_user_grade()
  )
);
