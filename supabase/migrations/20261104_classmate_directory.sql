-- Classmate directory: expose only non-sensitive public game profile fields
-- to authenticated students in their own grade.
create or replace function public.get_grade_classmate_profiles()
returns table (
  is_self boolean,
  display_name text,
  grade integer,
  total_xp bigint,
  selected_character_slug text,
  selected_variant_slug text
)
language plpgsql
security definer
set search_path = public, auth
as $$
declare
  v_grade integer;
begin
  select p.grade::integer
    into v_grade
  from public.profiles p
  where p.id = auth.uid()
    and p.role = 'student';

  if v_grade not in (9, 11) then
    raise exception 'Student profile or grade is not valid';
  end if;

  return query
  select
    (p.id = auth.uid()),
    coalesce(nullif(trim(p.display_name), ''), nullif(trim(p.username), ''), 'Student')::text,
    p.grade::integer,
    coalesce(x.total_xp, 0)::bigint,
    coalesce(a.selected_character_slug, 'explorer')::text,
    a.selected_variant_slug::text
  from public.profiles p
  left join lateral (
    select sum(l.xp_awarded)::bigint as total_xp
    from public.student_xp_ledger l
    where l.student_id = p.id
  ) x on true
  left join public.student_avatar_profiles a
    on a.student_id = p.id
  where p.role = 'student'
    and p.grade::integer = v_grade
  order by coalesce(x.total_xp, 0) desc, p.display_name asc;
end;
$$;

revoke all on function public.get_grade_classmate_profiles() from public;
grant execute on function public.get_grade_classmate_profiles() to authenticated;
