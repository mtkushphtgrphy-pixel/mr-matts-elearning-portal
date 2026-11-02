-- Mr. Matt's eLearning Portal
-- Phase 3F: grade-scoped achievement catalogue visibility.
-- Grade 9 students see Grade 9 Biology + shared achievements.
-- Grade 11 students see Grade 11 Chemistry + shared achievements.
-- Teachers can still inspect the complete catalogue.

begin;

alter table public.achievement_definitions
  add column if not exists grade_scope text not null default 'shared';

alter table public.achievement_definitions
  drop constraint if exists achievement_definitions_grade_scope_check;

alter table public.achievement_definitions
  add constraint achievement_definitions_grade_scope_check
  check (grade_scope in ('shared', '9', '11'));

-- Classify the existing catalogue. Subject-specific achievements are scoped
-- by their metric, slug, title, or description; everything else is shared.
update public.achievement_definitions
set grade_scope = case
  when condition_type in ('biology_questions', 'biology_correct')
    or slug ~* '(^|_)biology(_|$)'
    or lower(name) like '%grade 9 biology%'
    or lower(description) like '%grade 9 biology%'
    then '9'
  when condition_type in ('chemistry_questions', 'chemistry_correct')
    or slug ~* '(^|_)chemistry(_|$)'
    or lower(name) like '%grade 11 chemistry%'
    or lower(description) like '%grade 11 chemistry%'
    then '11'
  else 'shared'
end;

create index if not exists achievement_definitions_grade_scope_idx
  on public.achievement_definitions (grade_scope, category, threshold);

-- Replace the broad catalogue policy with grade-aware visibility.
drop policy if exists "Authenticated users read achievement catalogue"
  on public.achievement_definitions;
drop policy if exists "Students read grade-scoped achievement catalogue"
  on public.achievement_definitions;

create policy "Students read grade-scoped achievement catalogue"
on public.achievement_definitions
for select to authenticated
using (
  exists (
    select 1
    from public.profiles p
    where p.id = auth.uid()
      and p.role::text = 'student'
      and (achievement_definitions.grade_scope = 'shared'
           or achievement_definitions.grade_scope = p.grade::text)
  )
  or exists (
    select 1 from public.profiles p
    where p.id = auth.uid() and p.role::text = 'teacher'
  )
);

-- Do not expose stale or out-of-grade achievement progress rows to students.
drop policy if exists "Students read their own achievements"
  on public.student_achievements;
drop policy if exists "Students read their own grade-scoped achievements"
  on public.student_achievements;

create policy "Students read their own grade-scoped achievements"
on public.student_achievements
for select to authenticated
using (
  student_id = auth.uid()
  and exists (
    select 1
    from public.profiles p
    join public.achievement_definitions d
      on d.slug = student_achievements.achievement_slug
    where p.id = auth.uid()
      and p.role::text = 'student'
      and (d.grade_scope = 'shared' or d.grade_scope = p.grade::text)
  )
);

commit;
