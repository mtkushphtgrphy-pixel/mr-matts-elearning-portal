-- Full-catalogue achievement counts for RkBot and classmate player cards.
-- RkBot requires every achievement in the global catalogue, across all grade scopes.
-- Counts are catalogue-driven, so newly added achievements automatically increase the target.

begin;

create or replace function public.get_my_achievement_completion()
returns table (
  unlocked_count bigint,
  total_count bigint
)
language sql
security definer
set search_path = public, auth
as $$
  select
    count(*) filter (where sa.unlocked_at is not null)::bigint as unlocked_count,
    count(*)::bigint as total_count
  from public.achievement_definitions d
  left join public.student_achievements sa
    on sa.achievement_slug = d.slug
   and sa.student_id = auth.uid()
  where auth.uid() is not null;
$$;

revoke all on function public.get_my_achievement_completion() from public;
grant execute on function public.get_my_achievement_completion() to authenticated;

-- Extend the grade-limited public profile RPC with each student's earned
-- achievement count. SECURITY DEFINER allows counting across grade scopes
-- without exposing individual achievement records or other private data.
drop function if exists public.get_grade_classmate_profiles();

create function public.get_grade_classmate_profiles()
returns table (
  is_self boolean,
  display_name text,
  grade integer,
  total_xp bigint,
  selected_character_slug text,
  selected_variant_slug text,
  achievement_count bigint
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
    a.selected_variant_slug::text,
    coalesce(ac.achievement_count, 0)::bigint
  from public.profiles p
  left join lateral (
    select sum(l.xp_awarded)::bigint as total_xp
    from public.student_xp_ledger l
    where l.student_id = p.id
  ) x on true
  left join public.student_avatar_profiles a
    on a.student_id = p.id
  left join lateral (
    select count(*)::bigint as achievement_count
    from public.achievement_definitions d
    join public.student_achievements sa
      on sa.achievement_slug = d.slug
     and sa.student_id = p.id
     and sa.unlocked_at is not null
  ) ac on true
  where p.role = 'student'
    and p.grade::integer = v_grade
  order by coalesce(x.total_xp, 0) desc, p.display_name asc;
end;
$$;

revoke all on function public.get_grade_classmate_profiles() from public;
grant execute on function public.get_grade_classmate_profiles() to authenticated;

commit;
