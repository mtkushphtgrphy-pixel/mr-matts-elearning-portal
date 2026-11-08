-- Mr. Matt's eLearning Portal — student flashcard decks
-- Run once in the Supabase SQL Editor for the portal project.

begin;

create table if not exists public.student_flashcard_decks (
  id uuid primary key default gen_random_uuid(),
  student_id uuid not null references public.profiles(id) on delete cascade,
  grade smallint not null check (grade in (9, 11)),
  subject text not null check (subject in ('biology', 'chemistry')),
  title text not null check (char_length(trim(title)) between 1 and 100),
  topic text,
  source_title text,
  source_type text not null default 'manual'
    check (source_type in ('manual', 'AI topic', 'lesson', 'upload')),
  cards jsonb not null
    check (jsonb_typeof(cards) = 'array' and jsonb_array_length(cards) between 1 and 100),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists student_flashcard_decks_owner_updated_idx
  on public.student_flashcard_decks (student_id, updated_at desc);

alter table public.student_flashcard_decks enable row level security;
grant select, insert, update, delete on public.student_flashcard_decks to authenticated;

drop policy if exists "Students read their own flashcard decks" on public.student_flashcard_decks;
create policy "Students read their own flashcard decks"
on public.student_flashcard_decks for select to authenticated
using (
  student_id = auth.uid()
  and exists (
    select 1 from public.profiles p
    where p.id = auth.uid()
      and p.role::text = 'student'
      and p.grade = student_flashcard_decks.grade
  )
);

drop policy if exists "Students create their own flashcard decks" on public.student_flashcard_decks;
create policy "Students create their own flashcard decks"
on public.student_flashcard_decks for insert to authenticated
with check (
  student_id = auth.uid()
  and exists (
    select 1 from public.profiles p
    where p.id = auth.uid()
      and p.role::text = 'student'
      and p.grade = student_flashcard_decks.grade
  )
  and (
    (grade = 9 and subject = 'biology')
    or (grade = 11 and subject = 'chemistry')
  )
);

drop policy if exists "Students update their own flashcard decks" on public.student_flashcard_decks;
create policy "Students update their own flashcard decks"
on public.student_flashcard_decks for update to authenticated
using (student_id = auth.uid())
with check (
  student_id = auth.uid()
  and exists (
    select 1 from public.profiles p
    where p.id = auth.uid()
      and p.role::text = 'student'
      and p.grade = student_flashcard_decks.grade
  )
);

drop policy if exists "Students delete their own flashcard decks" on public.student_flashcard_decks;
create policy "Students delete their own flashcard decks"
on public.student_flashcard_decks for delete to authenticated
using (student_id = auth.uid());

commit;
