-- Keep cumulative character-collection achievements consistent.
-- Character collections are lifetime inventory counts, so do not subtract
-- achievement reset baselines from this metric.
-- Recalculate exact progress on refresh instead of preserving stale maxima.

do $$
declare
  v_oid oid;
  v_definition text;
  v_old_progress text := 'set progress=greatest(public.student_achievements.progress,excluded.progress),';
  v_new_progress text := 'set progress=excluded.progress,';
  v_old_baseline text := 'coalesce(b.baseline_progress,0)::integer as baseline_progress';
  v_new_baseline text := 'case when d.condition_type = ''characters_collected'' then 0 else coalesce(b.baseline_progress,0)::integer end as baseline_progress';
  s record;
begin
  select p.oid into v_oid
  from pg_proc p
  join pg_namespace n on n.oid=p.pronamespace
  where n.nspname='public'
    and p.proname='refresh_student_rewards'
    and pg_get_function_identity_arguments(p.oid)='p_student_id uuid';

  if v_oid is null then
    raise exception 'refresh_student_rewards(uuid) not found';
  end if;

  v_definition:=pg_get_functiondef(v_oid);

  if position(v_old_progress in v_definition)=0 then
    raise exception 'Expected progress upsert expression not found';
  end if;
  v_definition:=replace(v_definition,v_old_progress,v_new_progress);

  if position(v_old_baseline in v_definition)=0 then
    raise exception 'Expected progress baseline expression not found';
  end if;
  v_definition:=replace(v_definition,v_old_baseline,v_new_baseline);

  execute v_definition;

  -- Recalculate all G9/G11 students immediately using the corrected rules.
  for s in
    select id from public.profiles
    where role::text='student' and grade in (9,11)
  loop
    perform public.refresh_student_rewards(s.id);
  end loop;
end $$;
