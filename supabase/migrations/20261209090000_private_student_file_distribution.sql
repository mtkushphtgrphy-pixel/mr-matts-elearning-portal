-- Private file distribution for selected students (including isolated HTML assessments).
create table if not exists public.private_file_distributions (
  id uuid primary key default gen_random_uuid(),
  title text not null check (length(btrim(title)) between 2 and 160),
  description text not null default '',
  file_path text not null unique,
  file_name text not null,
  mime_type text not null default 'application/octet-stream',
  file_size bigint not null default 0 check (file_size >= 0),
  category text not null default 'file' check (category in ('file','assessment')),
  grade smallint check (grade is null or grade in (9,11)),
  published boolean not null default true,
  due_at timestamptz,
  expires_at timestamptz,
  created_by uuid not null references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now(),
  constraint private_file_due_after_created check (due_at is null or due_at >= created_at)
);

create table if not exists public.private_file_recipients (
  id uuid primary key default gen_random_uuid(),
  distribution_id uuid not null references public.private_file_distributions(id) on delete cascade,
  student_id uuid not null references public.profiles(id) on delete cascade,
  viewed_at timestamptz,
  created_at timestamptz not null default now(),
  unique (distribution_id, student_id)
);

create index if not exists private_file_distributions_created_by_idx
  on public.private_file_distributions(created_by, created_at desc);
create index if not exists private_file_recipients_student_idx
  on public.private_file_recipients(student_id, created_at desc);
create index if not exists private_file_recipients_distribution_idx
  on public.private_file_recipients(distribution_id);

alter table public.private_file_distributions enable row level security;
alter table public.private_file_recipients enable row level security;

grant select, insert, update, delete on public.private_file_distributions to authenticated;
grant select, insert, update, delete on public.private_file_recipients to authenticated;

drop policy if exists "Teachers manage private file distributions" on public.private_file_distributions;
create policy "Teachers manage private file distributions"
on public.private_file_distributions for all to authenticated
using (public.is_portal_teacher())
with check (public.is_portal_teacher() and created_by = auth.uid());

drop policy if exists "Assigned students read private file distributions" on public.private_file_distributions;
create policy "Assigned students read private file distributions"
on public.private_file_distributions for select to authenticated
using (
  published = true
  and exists (
    select 1 from public.private_file_recipients r
    where r.distribution_id = private_file_distributions.id
      and r.student_id = auth.uid()
  )
);

drop policy if exists "Teachers manage private file recipients" on public.private_file_recipients;
create policy "Teachers manage private file recipients"
on public.private_file_recipients for all to authenticated
using (public.is_portal_teacher())
with check (public.is_portal_teacher());

drop policy if exists "Students read their own private file assignments" on public.private_file_recipients;
create policy "Students read their own private file assignments"
on public.private_file_recipients for select to authenticated
using (student_id = auth.uid());

drop policy if exists "Students mark their own private files viewed" on public.private_file_recipients;
create policy "Students mark their own private files viewed"
on public.private_file_recipients for update to authenticated
using (student_id = auth.uid())
with check (student_id = auth.uid());

insert into storage.buckets (id, name, public, file_size_limit)
values ('private-student-files', 'private-student-files', false, 52428800)
on conflict (id) do update set public = false, file_size_limit = 52428800;

drop policy if exists "Teachers upload private student files" on storage.objects;
create policy "Teachers upload private student files"
on storage.objects for insert to authenticated
with check (bucket_id = 'private-student-files' and public.is_portal_teacher());

drop policy if exists "Teachers read private student files" on storage.objects;
create policy "Teachers read private student files"
on storage.objects for select to authenticated
using (bucket_id = 'private-student-files' and public.is_portal_teacher());

drop policy if exists "Teachers update private student files" on storage.objects;
create policy "Teachers update private student files"
on storage.objects for update to authenticated
using (bucket_id = 'private-student-files' and public.is_portal_teacher())
with check (bucket_id = 'private-student-files' and public.is_portal_teacher());

drop policy if exists "Teachers delete private student files" on storage.objects;
create policy "Teachers delete private student files"
on storage.objects for delete to authenticated
using (bucket_id = 'private-student-files' and public.is_portal_teacher());

drop policy if exists "Assigned students read private student files" on storage.objects;
create policy "Assigned students read private student files"
on storage.objects for select to authenticated
using (
  bucket_id = 'private-student-files'
  and exists (
    select 1
    from public.private_file_distributions d
    join public.private_file_recipients r on r.distribution_id = d.id
    where d.file_path = objects.name
      and d.published = true
      and r.student_id = auth.uid()
      and (d.expires_at is null or d.expires_at > now())
  )
);
