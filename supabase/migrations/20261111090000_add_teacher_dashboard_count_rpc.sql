create or replace function public.get_teacher_dashboard_counts()
returns jsonb
language plpgsql
security definer
set search_path = public
as $function$
declare
  v_uid uuid := auth.uid();
  v_result jsonb;
begin
  if v_uid is null then
    raise exception 'Authentication required';
  end if;

  if not exists (
    select 1 from public.profiles
    where id = v_uid and role::text = 'teacher'
  ) then
    raise exception 'Teacher access required';
  end if;

  select jsonb_build_object(
    'total_resources', (
      select count(*)::integer from public.resources where grade in (9, 11)
    ),
    'published_quizzes', (
      select count(*)::integer from public.quizzes
      where status = 'published' and grade in (9, 11)
    ),
    'published_announcements', (
      select count(*)::integer from public.announcements
      where created_by = v_uid and published is true
    )
  ) into v_result;

  return v_result;
end;
$function$;

revoke all on function public.get_teacher_dashboard_counts() from public, anon;
grant execute on function public.get_teacher_dashboard_counts() to authenticated;
