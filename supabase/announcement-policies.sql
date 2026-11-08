-- Mr. Matt's eLearning Portal
-- Secure announcement publishing for teachers and published announcement
-- visibility for students. Run once in the Supabase SQL Editor.
--
-- Teachers can manage only announcements they created.
-- Students can read only published announcements for their grade (or all grades).

grant usage on schema public to authenticated;
revoke all on table public.announcements from anon;
grant select, insert, update, delete on table public.announcements to authenticated;

alter table public.announcements enable row level security;

-- Teachers can view their own announcements (including drafts).
drop policy if exists "Teachers view their own announcements" on public.announcements;
create policy "Teachers view their own announcements"
on public.announcements
for select
to authenticated
using (
  public.current_user_role() = 'teacher'
  and created_by = (select auth.uid())
);

-- Students can view only published announcements for their grade.
-- A NULL grade means the announcement targets both grades.
drop policy if exists "Students view published announcements for their grade" on public.announcements;
create policy "Students view published announcements for their grade"
on public.announcements
for select
to authenticated
using (
  public.current_user_role() = 'student'
  and published is true
  and exists (
    select 1
    from public.profiles p
    where p.id = (select auth.uid())
      and p.role::text = 'student'
      and (announcements.grade is null or announcements.grade = p.grade)
  )
);

-- Only a teacher may create an announcement under their own account.
drop policy if exists "Teachers insert their own announcements" on public.announcements;
create policy "Teachers insert their own announcements"
on public.announcements
for insert
to authenticated
with check (
  public.current_user_role() = 'teacher'
  and created_by = (select auth.uid())
);

-- Only the original teacher may edit their announcement.
drop policy if exists "Teachers update their own announcements" on public.announcements;
create policy "Teachers update their own announcements"
on public.announcements
for update
to authenticated
using (
  public.current_user_role() = 'teacher'
  and created_by = (select auth.uid())
)
with check (
  public.current_user_role() = 'teacher'
  and created_by = (select auth.uid())
);

-- Only the original teacher may delete their announcement.
drop policy if exists "Teachers delete their own announcements" on public.announcements;
create policy "Teachers delete their own announcements"
on public.announcements
for delete
to authenticated
using (
  public.current_user_role() = 'teacher'
  and created_by = (select auth.uid())
);
