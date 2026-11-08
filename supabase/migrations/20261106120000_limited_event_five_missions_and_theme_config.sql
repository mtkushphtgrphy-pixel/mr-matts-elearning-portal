alter table public.limited_time_events
  add column if not exists theme_config jsonb not null default '{}'::jsonb;

alter table public.limited_time_event_objectives
  add column if not exists mission_category text not null default 'Challenge',
  add column if not exists difficulty text not null default 'Medium';

alter table public.limited_time_event_objectives
  drop constraint if exists limited_time_event_objectives_difficulty_check;
alter table public.limited_time_event_objectives
  add constraint limited_time_event_objectives_difficulty_check
  check (difficulty in ('Easy','Medium','Hard'));

create or replace function public.require_five_missions_before_event_publish()
returns trigger
language plpgsql
security definer
set search_path=public,pg_temp
as $$
declare
  v_mission_count integer;
  v_reward_count integer;
begin
  if new.status='published' and old.status is distinct from 'published' then
    select count(*) into v_mission_count
    from public.limited_time_event_objectives
    where event_id=new.id;

    select count(*) into v_reward_count
    from public.limited_time_event_rewards
    where event_id=new.id;

    if v_mission_count<>5 then
      raise exception 'A limited-time event must have exactly five approved objectives before it can be published (currently %).',v_mission_count;
    end if;
    if v_reward_count<1 then
      raise exception 'Assign an exclusive avatar reward before publishing this event.';
    end if;
    if jsonb_typeof(coalesce(new.theme_config,'{}'::jsonb))<>'object' then
      raise exception 'Event theme configuration must be a JSON object.';
    end if;
  end if;
  return new;
end;
$$;

drop trigger if exists limited_event_require_five_missions on public.limited_time_events;
create trigger limited_event_require_five_missions
before update of status on public.limited_time_events
for each row execute function public.require_five_missions_before_event_publish();

revoke all on function public.require_five_missions_before_event_publish() from public;
