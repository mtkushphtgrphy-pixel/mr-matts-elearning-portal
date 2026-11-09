-- Prevent exact duplicate question prompts across every teacher-created and student-generated quiz.
-- Near-duplicate screening is performed by the quiz-generation and teacher-save APIs.

create or replace function public.normalize_quiz_question_prompt(p_prompt text)
returns text
language sql
immutable
parallel safe
set search_path = pg_catalog
as $$
  select btrim(regexp_replace(lower(coalesce(p_prompt, '')), '[^a-z0-9]+', ' ', 'g'));
$$;

create or replace function public.enforce_global_quiz_question_uniqueness()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  normalized_prompt text;
  duplicate_id uuid;
begin
  normalized_prompt := public.normalize_quiz_question_prompt(new.prompt);

  if normalized_prompt is null or normalized_prompt = '' then
    return new;
  end if;

  perform pg_advisory_xact_lock(
    hashtext('global_quiz_question_prompt'),
    hashtext(normalized_prompt)
  );

  select qq.id
    into duplicate_id
    from public.quiz_questions qq
   where public.normalize_quiz_question_prompt(qq.prompt) = normalized_prompt
     and (tg_op = 'INSERT' or qq.id <> new.id)
   limit 1;

  if duplicate_id is not null then
    raise exception 'Duplicate quiz question: this question has already been used in another quiz. Please write a genuinely different question.'
      using errcode = '23505',
            constraint = 'quiz_questions_global_prompt_unique';
  end if;

  return new;
end;
$$;

create index if not exists idx_quiz_questions_normalized_prompt
  on public.quiz_questions (public.normalize_quiz_question_prompt(prompt));

drop trigger if exists quiz_questions_global_prompt_unique on public.quiz_questions;
create trigger quiz_questions_global_prompt_unique
before insert or update of prompt, quiz_id
on public.quiz_questions
for each row
execute function public.enforce_global_quiz_question_uniqueness();

revoke all on function public.enforce_global_quiz_question_uniqueness() from public, anon, authenticated;
