-- Interactive HTML examinations and PDF mark-paper submissions.
-- Run this migration in the Mr. Matt eLearning Supabase project.

begin;

create table if not exists public.html_practice_exams (
  id uuid primary key default gen_random_uuid(),
  title text not null,
  grade integer not null check (grade in (9,11)),
  subject text not null default 'Science',
  duration_seconds integer,
  max_score numeric(7,2) not null default 0,
  html_content text not null,
  marking_scheme text not null,
  published boolean not null default false,
  created_by uuid not null references public.profiles(id) on delete restrict,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint html_exam_content_size check (octet_length(html_content) <= 750000),
  constraint html_exam_scheme_size check (octet_length(marking_scheme) <= 100000)
);

create table if not exists public.html_exam_submissions (
  id uuid primary key default gen_random_uuid(),
  exam_id uuid not null references public.html_practice_exams(id) on delete cascade,
  student_id uuid not null references public.profiles(id) on delete cascade,
  status text not null default 'in_progress'
    check (status in ('in_progress','submitted','grading','graded','grading_failed')),
  answers_payload jsonb not null default '{}'::jsonb,
  grading_results jsonb not null default '[]'::jsonb,
  grading_progress integer not null default 0 check (grading_progress between 0 and 100),
  score numeric(7,2),
  max_score numeric(7,2),
  submitted_at timestamptz,
  graded_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists html_exam_submissions_student_idx
  on public.html_exam_submissions(student_id, created_at desc);
create index if not exists html_exam_submissions_exam_idx
  on public.html_exam_submissions(exam_id, created_at desc);

create table if not exists public.mark_paper_assignments (
  id uuid primary key default gen_random_uuid(),
  title text not null,
  grade integer not null check (grade in (9,11)),
  subject text not null default 'Science',
  max_score numeric(7,2) not null default 0,
  marking_scheme text not null,
  published boolean not null default false,
  created_by uuid not null references public.profiles(id) on delete restrict,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint mark_paper_scheme_size check (octet_length(marking_scheme) <= 100000)
);

create table if not exists public.mark_paper_submissions (
  id uuid primary key default gen_random_uuid(),
  assignment_id uuid not null references public.mark_paper_assignments(id) on delete cascade,
  student_id uuid not null references public.profiles(id) on delete cascade,
  pdf_path text not null,
  status text not null default 'uploaded'
    check (status in ('uploaded','grading','graded','grading_failed')),
  pages_total integer not null default 0 check (pages_total between 0 and 20),
  pages_graded integer not null default 0 check (pages_graded between 0 and 20),
  page_results jsonb not null default '[]'::jsonb,
  score numeric(7,2),
  max_score numeric(7,2),
  feedback text,
  submitted_at timestamptz not null default now(),
  graded_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists mark_paper_submissions_student_idx
  on public.mark_paper_submissions(student_id, created_at desc);
create index if not exists mark_paper_submissions_assignment_idx
  on public.mark_paper_submissions(assignment_id, created_at desc);

alter table public.html_practice_exams enable row level security;
alter table public.html_exam_submissions enable row level security;
alter table public.mark_paper_assignments enable row level security;
alter table public.mark_paper_submissions enable row level security;

drop policy if exists "Students read published HTML exams for their grade" on public.html_practice_exams;
create policy "Students read published HTML exams for their grade"
on public.html_practice_exams for select to authenticated
using (
  published = true and exists (
    select 1 from public.profiles p
    where p.id = (select auth.uid()) and p.role = 'student' and p.grade = html_practice_exams.grade
  )
);

drop policy if exists "Teachers manage HTML exams" on public.html_practice_exams;
create policy "Teachers manage HTML exams"
on public.html_practice_exams for all to authenticated
using (exists (select 1 from public.profiles p where p.id = (select auth.uid()) and p.role = 'teacher'))
with check (exists (select 1 from public.profiles p where p.id = (select auth.uid()) and p.role = 'teacher'));

drop policy if exists "Students read their HTML exam submissions" on public.html_exam_submissions;
create policy "Students read their HTML exam submissions"
on public.html_exam_submissions for select to authenticated
using (student_id = (select auth.uid()));

drop policy if exists "Teachers read HTML exam submissions" on public.html_exam_submissions;
create policy "Teachers read HTML exam submissions"
on public.html_exam_submissions for select to authenticated
using (exists (select 1 from public.profiles p where p.id = (select auth.uid()) and p.role = 'teacher'));

drop policy if exists "Students read published mark-paper assignments for their grade" on public.mark_paper_assignments;
create policy "Students read published mark-paper assignments for their grade"
on public.mark_paper_assignments for select to authenticated
using (
  published = true and exists (
    select 1 from public.profiles p
    where p.id = (select auth.uid()) and p.role = 'student' and p.grade = mark_paper_assignments.grade
  )
);

drop policy if exists "Teachers manage mark-paper assignments" on public.mark_paper_assignments;
create policy "Teachers manage mark-paper assignments"
on public.mark_paper_assignments for all to authenticated
using (exists (select 1 from public.profiles p where p.id = (select auth.uid()) and p.role = 'teacher'))
with check (exists (select 1 from public.profiles p where p.id = (select auth.uid()) and p.role = 'teacher'));

drop policy if exists "Students read their mark-paper submissions" on public.mark_paper_submissions;
create policy "Students read their mark-paper submissions"
on public.mark_paper_submissions for select to authenticated
using (student_id = (select auth.uid()));

drop policy if exists "Teachers read mark-paper submissions" on public.mark_paper_submissions;
create policy "Teachers read mark-paper submissions"
on public.mark_paper_submissions for select to authenticated
using (exists (select 1 from public.profiles p where p.id = (select auth.uid()) and p.role = 'teacher'));

revoke all on public.html_practice_exams from authenticated;
grant select (id,title,grade,subject,duration_seconds,max_score,html_content,published,created_by,created_at,updated_at) on public.html_practice_exams to authenticated;
grant insert, update, delete on public.html_practice_exams to authenticated;
grant select on public.html_exam_submissions to authenticated;
revoke all on public.mark_paper_assignments from authenticated;
grant select (id,title,grade,subject,max_score,published,created_by,created_at,updated_at) on public.mark_paper_assignments to authenticated;
grant insert, update, delete on public.mark_paper_assignments to authenticated;
grant select on public.mark_paper_submissions to authenticated;
grant all on public.html_practice_exams, public.html_exam_submissions,
  public.mark_paper_assignments, public.mark_paper_submissions to service_role;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('exam-submissions','exam-submissions',false,12582912,array['application/pdf'])
on conflict (id) do update set public=false, file_size_limit=12582912, allowed_mime_types=array['application/pdf'];

drop policy if exists "Students upload their own exam PDFs" on storage.objects;
create policy "Students upload their own exam PDFs"
on storage.objects for insert to authenticated
with check (
  bucket_id = 'exam-submissions'
  and (storage.foldername(name))[1] = (select auth.uid())::text
);

drop policy if exists "Students read their own exam PDFs" on storage.objects;
create policy "Students read their own exam PDFs"
on storage.objects for select to authenticated
using (
  bucket_id = 'exam-submissions'
  and (
    (storage.foldername(name))[1] = (select auth.uid())::text
    or exists (select 1 from public.profiles p where p.id = (select auth.uid()) and p.role = 'teacher')
  )
);

commit;
