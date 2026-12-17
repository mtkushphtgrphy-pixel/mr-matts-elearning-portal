-- Store a private PDF markscheme alongside each interactive HTML exam.
alter table public.html_practice_exams
  add column if not exists markscheme_pdf_path text;
alter table public.mark_paper_assignments
  add column if not exists markscheme_pdf_path text;

drop policy if exists "Teachers upload private exam markschemes" on storage.objects;
create policy "Teachers upload private exam markschemes"
on storage.objects for insert to authenticated
with check (
  bucket_id = 'exam-submissions'
  and (storage.foldername(name))[1] = 'teachers'
  and (storage.foldername(name))[2] = (select auth.uid())::text
  and exists (
    select 1 from public.profiles p
    where p.id = (select auth.uid()) and p.role = 'teacher'
  )
);
