-- Fix pgcrypto function resolution in XP triggers/RPCs.
-- Supabase commonly installs pgcrypto in the extensions schema. These
-- SECURITY DEFINER routines previously searched only public/pg_temp, so
-- digest(text, text) could not be resolved when an exam was submitted.
--
-- Also fingerprint AI-generated exam questions from their frozen snapshots,
-- because those rows intentionally have a NULL question_id.
--
-- Run once in the Supabase SQL Editor as project owner.

begin;

create schema if not exists extensions;
create extension if not exists pgcrypto with schema extensions;

create or replace function public.award_exam_completion_xp()
returns trigger
language plpgsql
security definer
set search_path = public, extensions, pg_temp
as $$
declare
  v_fingerprint text;
  v_xp integer;
begin
  if new.status <> 'graded' or old.status = 'graded' then return new; end if;
  if coalesce(new.max_score,0) <= 0 or coalesce(new.score,0) <= 0 then return new; end if;

  select encode(
    digest(
      string_agg(
        coalesce(q.question_id::text, q.question_snapshot::text),
        ',' order by q.position
      ),
      'sha256'
    ),
    'hex'
  )
  into v_fingerprint
  from public.exam_attempt_questions q
  where q.exam_attempt_id = new.id;

  if v_fingerprint is null then return new; end if;

  v_xp := least(200, greatest(0, round(200.0 * new.score / new.max_score)::integer));
  if v_xp > 0 then
    perform public._apply_student_xp(
      new.student_id, 'exam', v_fingerprint, v_xp,
      jsonb_build_object('attempt_id',new.id,'score',new.score,'max_score',new.max_score,'grade',new.grade)
    );
  end if;
  return new;
end;
$$;

alter function public.record_flashcard_xp_event(uuid, text)
  set search_path = public, extensions, pg_temp;

commit;
