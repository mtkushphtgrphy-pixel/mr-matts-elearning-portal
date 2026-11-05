-- Stage 3: bounded student reward backfill.
-- Run after Stages 1 and 2. Each call processes at most 25 students by default.
-- Repeat the SELECT until it returns 0. Existing XP and unlocked rewards are preserved.
begin;

create or replace function public.process_student_reward_refresh_batch(
  p_batch_size integer default 25
)
returns integer
language plpgsql
security definer
set search_path = public, pg_temp
as $function$
declare
  v_student_id uuid;
  v_processed integer := 0;
  v_limit integer := greatest(1, least(coalesce(p_batch_size,25),100));
begin
  for v_student_id in
    select q.student_id
    from public.student_reward_refresh_queue q
    order by q.requested_at, q.student_id
    limit v_limit
    for update skip locked
  loop
    perform public.refresh_student_rewards(v_student_id);
    delete from public.student_reward_refresh_queue
    where student_id=v_student_id;
    v_processed := v_processed + 1;
  end loop;

  return v_processed;
end;
$function$;

revoke all on function public.process_student_reward_refresh_batch(integer) from public,anon,authenticated;

-- Queue all existing Grade 9 and Grade 11 students. This is intentionally
-- cheap; actual recalculation is performed in small, repeatable batches.
insert into public.student_reward_refresh_queue(student_id, requested_at)
select id, now()
from public.profiles
where role::text='student' and grade in (9,11)
on conflict (student_id) do update
set requested_at=excluded.requested_at;

commit;

-- In the SQL Editor, run this repeatedly until the result is 0:
-- select public.process_student_reward_refresh_batch(25);
