create or replace function public.guard_limited_event_objective_changes()
returns trigger
language plpgsql
security definer
set search_path=public,pg_temp
as $$
declare
  v_event_id uuid;
  v_count integer;
begin
  if tg_op='DELETE' then
    v_event_id:=old.event_id;
  else
    v_event_id:=new.event_id;
  end if;

  if exists(select 1 from public.limited_time_events where id=v_event_id and status='published') then
    raise exception 'Unpublish this event before changing its five approved missions.';
  end if;

  if tg_op='INSERT' or (tg_op='UPDATE' and old.event_id is distinct from new.event_id) then
    select count(*) into v_count from public.limited_time_event_objectives where event_id=v_event_id;
    if v_count>=5 then
      raise exception 'An event can contain no more than five objectives.';
    end if;
  end if;

  if tg_op='DELETE' then return old; else return new; end if;
end;
$$;

drop trigger if exists limited_event_objective_change_guard on public.limited_time_event_objectives;
create trigger limited_event_objective_change_guard
before insert or update or delete on public.limited_time_event_objectives
for each row execute function public.guard_limited_event_objective_changes();

revoke all on function public.guard_limited_event_objective_changes() from public;
