-- Exam Simulation review notebook: cross-device, account-based persistence.
-- Run this migration in the Supabase SQL Editor after the existing exam migrations.

begin;

create table if not exists public.student_exam_reviews (
  id uuid primary key default gen_random_uuid(),
  student_id uuid not null references auth.users(id) on delete cascade,
  exam_attempt_id uuid not null references public.exam_attempts(id) on delete cascade,
  exam_attempt_question_id uuid not null references public.exam_attempt_questions(id) on delete cascade,
  position integer not null,
  question_prompt text not null,
  topic text not null default 'Exam simulation',
  student_answer text not null default '',
  correct_answer text not null default '',
  explanation text not null default '',
  occurrence_count integer not null default 1,
  first_missed_at timestamptz not null default now(),
  last_missed_at timestamptz not null default now(),
  understood_at timestamptz,
  created_at timestamptz not null default now(),
  unique (exam_attempt_question_id)
);

create index if not exists student_exam_reviews_student_recent_idx
  on public.student_exam_reviews (student_id, last_missed_at desc);

alter table public.student_exam_reviews enable row level security;

drop policy if exists "Students can read their own exam reviews" on public.student_exam_reviews;
create policy "Students can read their own exam reviews"
  on public.student_exam_reviews for select to authenticated
  using (student_id = auth.uid());

drop policy if exists "Students can update their own exam review status" on public.student_exam_reviews;
create policy "Students can update their own exam review status"
  on public.student_exam_reviews for update to authenticated
  using (student_id = auth.uid())
  with check (student_id = auth.uid());

revoke all on public.student_exam_reviews from anon, authenticated;
grant select on public.student_exam_reviews to authenticated;
grant update (understood_at) on public.student_exam_reviews to authenticated;

create or replace function public.sync_exam_review_entries(p_exam_attempt_id uuid)
returns integer
language plpgsql
security definer
set search_path = public
as $$
declare
  v_student_id uuid := auth.uid();
  v_status text;
  v_count integer := 0;
begin
  if v_student_id is null then
    raise exception 'Authentication required';
  end if;

  select status::text into v_status
  from public.exam_attempts
  where id = p_exam_attempt_id
    and student_id = v_student_id;

  if not found then
    raise exception 'Exam attempt not found';
  end if;

  -- The answer key is never copied into the review notebook while an exam
  -- is in progress. The database, not the browser, verifies submission.
  if v_status <> 'graded' then
    raise exception 'Submit the examination before reviewing its answers';
  end if;

  insert into public.student_exam_reviews (
    student_id, exam_attempt_id, exam_attempt_question_id, position,
    question_prompt, topic, student_answer, correct_answer, explanation,
    occurrence_count, first_missed_at, last_missed_at
  )
  select
    v_student_id,
    a.id,
    q.id,
    q.position,
    coalesce(q.question_snapshot ->> 'prompt', 'Question ' || q.position::text),
    coalesce(nullif(q.question_snapshot ->> 'topic', ''), a.title, 'Exam simulation'),
    coalesce(nullif(r.student_answer, ''), 'Not answered'),
    coalesce(g.correct_answer_snapshot, ''),
    coalesce(g.feedback, ''),
    1,
    coalesce(a.submitted_at, now()),
    coalesce(a.submitted_at, now())
  from public.exam_attempts a
  join public.exam_attempt_questions q on q.exam_attempt_id = a.id
  left join public.exam_attempt_responses r on r.exam_attempt_question_id = q.id
  left join public.exam_response_grading g on g.exam_attempt_question_id = q.id
  where a.id = p_exam_attempt_id
    and a.student_id = v_student_id
    and (
      coalesce(g.is_correct, false) = false
      or lower(trim(coalesce(r.student_answer, ''))) = 'i don''t know'
      or trim(coalesce(r.student_answer, '')) = ''
    )
  on conflict (exam_attempt_question_id) do update set
    student_answer = excluded.student_answer,
    correct_answer = excluded.correct_answer,
    explanation = excluded.explanation,
    last_missed_at = excluded.last_missed_at;

  get diagnostics v_count = row_count;
  return v_count;
end;
$$;

revoke all on function public.sync_exam_review_entries(uuid) from public, anon;
grant execute on function public.sync_exam_review_entries(uuid) to authenticated;

commit;
