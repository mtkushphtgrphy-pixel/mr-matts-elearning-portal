-- Let students preview published upcoming event missions and Battle Pass rewards.
-- Progress tracking remains gated by the existing event-start checks in the tracking RPCs.
drop policy if exists "Students read applicable objectives" on public.limited_time_event_objectives;
create policy "Students read published event objectives for preview"
on public.limited_time_event_objectives
for select to authenticated
using (
 exists(
  select 1
  from public.limited_time_events e
  join public.profiles p on p.id=(select auth.uid())
  where e.id=limited_time_event_objectives.event_id
    and e.status='published'
    and now()<e.ends_at
    and p.role::text='student'
    and (e.grade_scope='shared' or e.grade_scope=p.grade::text)
 )
);

drop policy if exists "Students and teachers read event pass rewards" on public.limited_time_event_pass_rewards;
create policy "Students and teachers preview published event pass rewards"
on public.limited_time_event_pass_rewards
for select to authenticated
using (
 public.is_portal_teacher()
 or exists(
  select 1
  from public.limited_time_events e
  join public.profiles p on p.id=(select auth.uid())
  where e.id=limited_time_event_pass_rewards.event_id
    and e.status='published'
    and now()<e.ends_at
    and p.role::text='student'
    and (e.grade_scope='shared' or e.grade_scope=p.grade::text)
 )
);
