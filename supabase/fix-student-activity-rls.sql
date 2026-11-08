-- Fix student_activity writes without exposing direct table INSERT access.
-- Run in the Supabase SQL Editor as the project owner.

begin;

-- Students can read only their own activity rows for the portal timeline/streak.
alter table public.student_activity enable row level security;
grant select on public.student_activity to authenticated;

drop policy if exists "Students read own activity" on public.student_activity;
create policy "Students read own activity"
on public.student_activity
for select
to authenticated
using (student_id = auth.uid());

-- Write activity through a trusted function. The student ID is taken from the
-- authenticated session, never from a client-supplied argument.
create or replace function public.log_student_activity(
  p_activity_type text,
  p_description text,
  p_resource_id uuid default null,
  p_quiz_id uuid default null
)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_activity_id uuid;
begin
  if auth.uid() is null then
    raise exception 'Authentication required';
  end if;

  if not exists (
    select 1
    from public.profiles p
    where p.id = auth.uid()
      and p.role::text = 'student'
  ) then
    raise exception 'Student profile not found';
  end if;

  if p_activity_type not in ('presentation_opened', 'quiz_completed') then
    raise exception 'Unsupported student activity type';
  end if;

  insert into public.student_activity (
    student_id,
    activity_type,
    description,
    resource_id,
    quiz_id
  )
  values (
    auth.uid(),
    p_activity_type,
    coalesce(p_description, ''),
    p_resource_id,
    p_quiz_id
  )
  returning id into v_activity_id;

  return v_activity_id;
end;
$$;

revoke all on function public.log_student_activity(text, text, uuid, uuid) from public, anon;
grant execute on function public.log_student_activity(text, text, uuid, uuid) to authenticated;

commit;
