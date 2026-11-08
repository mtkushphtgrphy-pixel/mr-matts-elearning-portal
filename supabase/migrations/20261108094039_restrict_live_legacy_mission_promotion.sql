-- Only allow the is_battle_pass_mission flag to change during live legacy-objective promotion.
CREATE OR REPLACE FUNCTION public.guard_limited_event_objective_changes()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare v_event_id uuid;
begin
  v_event_id := case when tg_op='DELETE' then old.event_id else new.event_id end;
  if exists(select 1 from public.limited_time_events where id=v_event_id and status='published') then
    if tg_op='INSERT' and public.is_portal_teacher() then
      return new;
    end if;
    if tg_op='UPDATE' and public.is_portal_teacher()
       and old.is_battle_pass_mission=false and new.is_battle_pass_mission=true
       and (to_jsonb(old)-'is_battle_pass_mission')=(to_jsonb(new)-'is_battle_pass_mission') then
      return new;
    end if;
    raise exception 'Existing missions on a live event cannot be edited or removed. Add a new mission instead.';
  end if;
  if tg_op='DELETE' then return old; else return new; end if;
end;
$function$
;
