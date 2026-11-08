-- Progressive missions, teacher-only append support for live events, and catalog-validated Battle Pass reward slots.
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
    raise exception 'Existing missions on a live event cannot be edited or removed. Add a new mission instead.';
  end if;
  if tg_op='DELETE' then return old; else return new; end if;
end;
$function$


CREATE OR REPLACE FUNCTION public.require_five_missions_before_event_publish()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare v_mission_count integer;v_avatar_count integer;v_pass_count integer;v_free_count integer;v_paid_count integer;
begin
 if new.status='published' and old.status is distinct from 'published' then
  select count(*) into v_mission_count from public.limited_time_event_objectives
    where event_id=new.id and is_battle_pass_mission=true;
  select count(*) into v_avatar_count from public.limited_time_event_rewards r
    join public.avatar_characters c on c.slug=r.character_slug
    where r.event_id=new.id and c.event_id=new.id;
  select count(*) into v_pass_count from public.limited_time_event_pass_rewards
    where event_id=new.id and pass_track in ('free','paid');
  select count(*) into v_free_count from public.limited_time_event_pass_rewards
    where event_id=new.id and pass_track='free';
  select count(*) into v_paid_count from public.limited_time_event_pass_rewards
    where event_id=new.id and pass_track='paid';
  if v_mission_count<1 then raise exception 'Add at least one mission before publishing.'; end if;
  if v_avatar_count<>1 then raise exception 'Upload and save the event-exclusive avatar artwork before publishing.'; end if;
  if v_pass_count<>16 or v_free_count<>8 or v_paid_count<>8 then
    raise exception 'Configure all 8 levels on both Battle Pass tracks (free: %, paid: %).',v_free_count,v_paid_count;
  end if;
  if exists(select 1 from public.limited_time_event_pass_rewards
    where event_id=new.id and pass_track in ('free','paid') and
      ((level=8 and reward_type<>'avatar') or (level<8 and reward_type='avatar'))) then
    raise exception 'Level 8 must be the avatar choice and all earlier levels must use other reward types.';
  end if;
  if jsonb_typeof(coalesce(new.theme_config,'{}'::jsonb))<>'object' then
    raise exception 'Event theme configuration must be a JSON object.';
  end if;
 end if;
 return new;
end;
$function$


CREATE OR REPLACE FUNCTION public.save_limited_event_configuration(p_event_id uuid, p_objectives jsonb, p_rewards jsonb, p_publish boolean DEFAULT false)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
 v_status text;v_objective_count integer;v_reward_count integer;v_free_count integer;v_paid_count integer;v_avatar_count integer;v_mission record;
begin
 if not public.is_portal_teacher() then raise exception 'Teacher permission required'; end if;
 select status into v_status from public.limited_time_events where id=p_event_id for update;
 if not found then raise exception 'Event not found'; end if;
 if jsonb_typeof(coalesce(p_objectives,'[]'::jsonb))<>'array' or jsonb_typeof(coalesce(p_rewards,'[]'::jsonb))<>'array' then raise exception 'Mission and reward data must be arrays'; end if;

 -- In draft mode, removing a saved row from the board removes that objective.
 -- Live event objectives are never deleted; teachers append new ones instead.
 if v_status<>'published' then
  delete from public.limited_time_event_objectives o where o.event_id=p_event_id
   and not exists(select 1 from jsonb_to_recordset(coalesce(p_objectives,'[]'::jsonb)) as m(id uuid) where m.id=o.id);
 end if;

 for v_mission in select * from jsonb_to_recordset(coalesce(p_objectives,'[]'::jsonb)) as x(
  id uuid,title text,description text,objective_type text,target integer,verification_mode text,
  display_order integer,mission_category text,difficulty text,mission_period text,bpxp_reward integer
 ) loop
  if v_mission.id is not null then
   if v_status<>'published' then
    update public.limited_time_event_objectives set title=v_mission.title,description=coalesce(v_mission.description,''),
     objective_type=v_mission.objective_type,target=v_mission.target,verification_mode=v_mission.verification_mode,
     display_order=coalesce(v_mission.display_order,0),mission_category=coalesce(v_mission.mission_category,'Challenge'),
     difficulty=coalesce(v_mission.difficulty,'Medium'),mission_period=coalesce(v_mission.mission_period,'weekly'),
     bpxp_reward=coalesce(v_mission.bpxp_reward,0),is_battle_pass_mission=true
    where id=v_mission.id and event_id=p_event_id;
   end if;
  else
   insert into public.limited_time_event_objectives(event_id,title,description,objective_type,target,verification_mode,
    display_order,mission_category,difficulty,is_battle_pass_mission,mission_period,bpxp_reward)
   values(p_event_id,v_mission.title,coalesce(v_mission.description,''),v_mission.objective_type,v_mission.target,
    v_mission.verification_mode,coalesce(v_mission.display_order,0),coalesce(v_mission.mission_category,'Challenge'),
    coalesce(v_mission.difficulty,'Medium'),true,coalesce(v_mission.mission_period,'weekly'),coalesce(v_mission.bpxp_reward,0));
  end if;
 end loop;

 insert into public.limited_time_event_pass_rewards(event_id,level,objective_id,reward_type,reward_value,reward_config,pass_track,required_bpxp)
 select p_event_id,x.level,null,x.reward_type,coalesce(x.reward_value,''),coalesce(x.reward_config,'{}'::jsonb),x.pass_track,coalesce(x.required_bpxp,0)
 from jsonb_to_recordset(coalesce(p_rewards,'[]'::jsonb)) as x(level smallint,reward_type text,reward_value text,reward_config jsonb,pass_track text,required_bpxp integer)
 on conflict(event_id,pass_track,level) do update set reward_type=excluded.reward_type,reward_value=excluded.reward_value,
  reward_config=excluded.reward_config,required_bpxp=excluded.required_bpxp;

 select count(*) into v_objective_count from public.limited_time_event_objectives where event_id=p_event_id and is_battle_pass_mission;
 select count(*) into v_reward_count from public.limited_time_event_pass_rewards where event_id=p_event_id and pass_track in ('free','paid');
 select count(*) into v_free_count from public.limited_time_event_pass_rewards where event_id=p_event_id and pass_track='free';
 select count(*) into v_paid_count from public.limited_time_event_pass_rewards where event_id=p_event_id and pass_track='paid';

 if exists(select 1 from public.limited_time_event_pass_rewards where event_id=p_event_id and pass_track in ('free','paid') and level=8 and reward_type<>'avatar') then
  raise exception 'Level 8 is reserved for the exclusive choice between the two event avatars.';
 end if;
 if exists(select 1 from public.limited_time_event_pass_rewards where event_id=p_event_id and pass_track in ('free','paid') and level<8 and reward_type='avatar') then
  raise exception 'The exclusive avatar choice is reserved for Level 8.';
 end if;
 if exists(select 1 from public.limited_time_event_pass_rewards r where r.event_id=p_event_id and r.pass_track in ('free','paid') and r.reward_type='lootbox'
  and r.reward_value<>'' and not exists(select 1 from public.avatar_lootbox_catalog c where c.chest_slug=r.reward_value and c.is_active)) then
  raise exception 'Choose an active lootbox from the lootbox selector.';
 end if;
 if exists(select 1 from public.limited_time_event_pass_rewards r where r.event_id=p_event_id and r.pass_track in ('free','paid') and r.reward_type='avatar_frame'
  and r.reward_value<>'' and not exists(select 1 from public.avatar_frames f where f.slug=r.reward_value and f.is_active)) then
  raise exception 'Choose an active avatar frame from the frame selector.';
 end if;

 if p_publish then
  if v_objective_count<1 then raise exception 'Add at least one mission before publishing.'; end if;
  if not exists(select 1 from public.limited_time_event_objectives where event_id=p_event_id and is_battle_pass_mission and mission_period='weekly') then
   raise exception 'Add at least one weekly mission before publishing. Daily missions can be added throughout the event.';
  end if;
  if v_reward_count<>16 or v_free_count<>8 or v_paid_count<>8 then raise exception 'Configure all 8 levels on both tracks (free: %, paid: %).',v_free_count,v_paid_count; end if;
  if exists(select 1 from public.limited_time_event_pass_rewards where event_id=p_event_id and pass_track in ('free','paid') and length(trim(reward_value))=0) then
   raise exception 'Every Battle Pass level needs a reward value before publishing.';
  end if;
  if exists(select 1 from public.limited_time_event_pass_rewards r where r.event_id=p_event_id and r.pass_track in ('free','paid') and r.level=8
   and (jsonb_typeof(r.reward_config->'choices')<>'array' or jsonb_array_length(coalesce(r.reward_config->'choices','[]'::jsonb))<>2
    or (select count(*) from public.avatar_character_variants v where v.character_slug=r.reward_value and v.is_active
      and v.slug in (select jsonb_array_elements_text(r.reward_config->'choices')))<>2)) then
   raise exception 'Level 8 must contain the two uploaded avatar variants as its choice.';
  end if;
  if exists(select 1 from public.limited_time_event_pass_rewards r where r.event_id=p_event_id and r.pass_track in ('free','paid') and r.reward_type='lootbox'
   and not exists(select 1 from public.avatar_lootbox_catalog c where c.chest_slug=r.reward_value and c.is_active)) then
   raise exception 'Choose an active lootbox for every lootbox reward.';
  end if;
  if exists(select 1 from public.limited_time_event_pass_rewards r where r.event_id=p_event_id and r.pass_track in ('free','paid') and r.reward_type='avatar_frame'
   and not exists(select 1 from public.avatar_frames f where f.slug=r.reward_value and f.is_active)) then
   raise exception 'Choose an active avatar frame for every frame reward.';
  end if;
  select count(*) into v_avatar_count from public.limited_time_event_rewards r join public.avatar_characters c on c.slug=r.character_slug
   where r.event_id=p_event_id and c.event_id=p_event_id;
  if v_avatar_count<>1 then raise exception 'Upload and save the event-exclusive avatar artwork before publishing.'; end if;
  update public.limited_time_events set status='published',updated_at=now() where id=p_event_id;
 end if;
 return jsonb_build_object('success',true,'event_id',p_event_id,'published',p_publish or v_status='published',
  'missions_saved',v_objective_count,'free_rewards_saved',v_free_count,'paid_rewards_saved',v_paid_count);
end;
$function$

