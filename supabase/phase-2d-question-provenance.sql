-- Mr. Matt's eLearning Portal 2.0
-- Phase 2D: question-source provenance and attribution.
-- Run after the Phase 2B exam simulation migration.
-- This records where a quiz's question ideas/content came from; it does not
-- scrape or reproduce copyrighted papers. Teachers remain responsible for
-- checking reuse rights and approving every question before publication.

begin;

create table if not exists public.quiz_source_metadata (
  quiz_id uuid primary key references public.quizzes(id) on delete cascade,
  source_type text not null default 'teacher_created'
    check (source_type in (
      'teacher_created',
      'original_exam_style',
      'open_licensed',
      'authorised_past_paper',
      'official_reference_only'
    )),
  source_title text,
  source_url text,
  licence_basis text,
  attribution_notes text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint quiz_source_url_https check (
    source_url is null or source_url ~ '^https://'
  )
);

create index if not exists quiz_source_metadata_type_idx
  on public.quiz_source_metadata(source_type);

alter table public.quiz_source_metadata enable row level security;

drop policy if exists quiz_source_metadata_teacher_select on public.quiz_source_metadata;
create policy quiz_source_metadata_teacher_select
on public.quiz_source_metadata for select to authenticated
using (
  exists (
    select 1 from public.quizzes q
    where q.id = quiz_source_metadata.quiz_id
      and q.created_by = auth.uid()
  )
);

drop policy if exists quiz_source_metadata_teacher_insert on public.quiz_source_metadata;
create policy quiz_source_metadata_teacher_insert
on public.quiz_source_metadata for insert to authenticated
with check (
  exists (
    select 1 from public.quizzes q
    where q.id = quiz_source_metadata.quiz_id
      and q.created_by = auth.uid()
  )
);

drop policy if exists quiz_source_metadata_teacher_update on public.quiz_source_metadata;
create policy quiz_source_metadata_teacher_update
on public.quiz_source_metadata for update to authenticated
using (
  exists (
    select 1 from public.quizzes q
    where q.id = quiz_source_metadata.quiz_id
      and q.created_by = auth.uid()
  )
)
with check (
  exists (
    select 1 from public.quizzes q
    where q.id = quiz_source_metadata.quiz_id
      and q.created_by = auth.uid()
  )
);

grant select, insert, update on public.quiz_source_metadata to authenticated;
revoke all on public.quiz_source_metadata from anon;

commit;
