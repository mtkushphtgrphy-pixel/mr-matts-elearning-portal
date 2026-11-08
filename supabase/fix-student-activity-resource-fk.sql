-- Fix student activity resource FK failures.
-- resource_id is optional metadata; activity descriptions already identify the opened item.
-- Do not persist a resource UUID unless the application has a stable FK mapping.

begin;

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
    select 1 from public.profiles p
    where p.id = auth.uid() and p.role::text = 'student'
  ) then
    raise exception 'Student profile not found';
  end if;

  if p_activity_type not in ('presentation_opened', 'quiz_completed') then
    raise exception 'Unsupported student activity type';
  end if;

  insert into public.student_activity (
    student_id, activity_type, description, resource_id, quiz_id
  )
  values (
    auth.uid(),
    p_activity_type,
    coalesce(p_description, ''),
    null, -- avoid a stale/mismatched resource FK; the description retains context
    p_quiz_id
  )
  returning id into v_activity_id;

  return v_activity_id;
end;
$$;

revoke all on function public.log_student_activity(text, text, uuid, uuid) from public, anon;
grant execute on function public.log_student_activity(text, text, uuid, uuid) to authenticated;

commit;
