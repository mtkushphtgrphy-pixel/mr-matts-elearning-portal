-- Consolidate role-specific SELECT policies for the new examination tables.
begin;

drop policy if exists "Students read published HTML exams for their grade" on public.html_practice_exams;
drop policy if exists "Teachers manage HTML exams" on public.html_practice_exams;
create policy "Students and teachers read permitted HTML exams"
on public.html_practice_exams for select to authenticated
using (
  exists (select 1 from public.profiles p where p.id=(select auth.uid()) and p.role='teacher')
  or (
    published=true and exists (
      select 1 from public.profiles p
      where p.id=(select auth.uid()) and p.role='student' and p.grade=html_practice_exams.grade
    )
  )
);
create policy "Teachers insert HTML exams"
on public.html_practice_exams for insert to authenticated
with check (exists (select 1 from public.profiles p where p.id=(select auth.uid()) and p.role='teacher'));
create policy "Teachers update HTML exams"
on public.html_practice_exams for update to authenticated
using (exists (select 1 from public.profiles p where p.id=(select auth.uid()) and p.role='teacher'))
with check (exists (select 1 from public.profiles p where p.id=(select auth.uid()) and p.role='teacher'));
create policy "Teachers delete HTML exams"
on public.html_practice_exams for delete to authenticated
using (exists (select 1 from public.profiles p where p.id=(select auth.uid()) and p.role='teacher'));

drop policy if exists "Students read their HTML exam submissions" on public.html_exam_submissions;
drop policy if exists "Teachers read HTML exam submissions" on public.html_exam_submissions;
create policy "Students and teachers read permitted HTML submissions"
on public.html_exam_submissions for select to authenticated
using (
  student_id=(select auth.uid())
  or exists (select 1 from public.profiles p where p.id=(select auth.uid()) and p.role='teacher')
);

drop policy if exists "Students read published mark-paper assignments for their grade" on public.mark_paper_assignments;
drop policy if exists "Teachers manage mark-paper assignments" on public.mark_paper_assignments;
create policy "Students and teachers read permitted mark-paper assignments"
on public.mark_paper_assignments for select to authenticated
using (
  exists (select 1 from public.profiles p where p.id=(select auth.uid()) and p.role='teacher')
  or (
    published=true and exists (
      select 1 from public.profiles p
      where p.id=(select auth.uid()) and p.role='student' and p.grade=mark_paper_assignments.grade
    )
  )
);
create policy "Teachers insert mark-paper assignments"
on public.mark_paper_assignments for insert to authenticated
with check (exists (select 1 from public.profiles p where p.id=(select auth.uid()) and p.role='teacher'));
create policy "Teachers update mark-paper assignments"
on public.mark_paper_assignments for update to authenticated
using (exists (select 1 from public.profiles p where p.id=(select auth.uid()) and p.role='teacher'))
with check (exists (select 1 from public.profiles p where p.id=(select auth.uid()) and p.role='teacher'));
create policy "Teachers delete mark-paper assignments"
on public.mark_paper_assignments for delete to authenticated
using (exists (select 1 from public.profiles p where p.id=(select auth.uid()) and p.role='teacher'));

drop policy if exists "Students read their mark-paper submissions" on public.mark_paper_submissions;
drop policy if exists "Teachers read mark-paper submissions" on public.mark_paper_submissions;
create policy "Students and teachers read permitted mark-paper submissions"
on public.mark_paper_submissions for select to authenticated
using (
  student_id=(select auth.uid())
  or exists (select 1 from public.profiles p where p.id=(select auth.uid()) and p.role='teacher')
);

commit;
