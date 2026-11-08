-- Atomic teacher save for event missions and the two Battle Pass tracks.
create or replace function public.save_limited_event_configuration(
  p_event_id uuid, p_objectives jsonb, p_rewards jsonb, p_publish boolean default false
) returns jsonb language plpgsql security definer set search_path=public,pg_temp as $function$
declare v_objective_count integer; v_reward_count integer; v_free_count integer; v_paid_count integer; v_avatar_count integer;
begin
  if not public.is_portal_teacher() then raise exception 'Teacher permission required'; end if;
  if p_event_id is null or not exists(select 1 from public.limited_time_events where id=p_event_id) then raise exception 'Event not found'; end if;
  if jsonb_typeof(coalesce(p_objectives,'[]'::jsonb)) <> 'array' or jsonb_typeof(coalesce(p_rewards,'[]'::jsonb)) <> 'array' then
    raise exception 'Mission and reward data must be arrays';
  end if;
  update public.limited_time_events set status='draft',updated_at=now() where id=p_event_id and status <> 'draft';
  delete from public.limited_time_event_objectives where event_id=p_event_id;
  delete from public.limited_time_event_pass_rewards where event_id=p_event_id and pass_track in ('free','paid');
  insert into public.limited_time_event_objectives(event_id,title,description,objective_type,target,verification_mode,display_order,mission_category,difficulty,is_battle_pass_mission,mission_period,bpxp_reward)
  select p_event_id,x.title,coalesce(x.description,''),x.objective_type,x.target,x.verification_mode,x.display_order,coalesce(x.mission_category,'Challenge'),coalesce(x.difficulty,'Medium'),true,coalesce(x.mission_period,'weekly'),coalesce(x.bpxp_reward,0)
  from jsonb_to_recordset(coalesce(p_objectives,'[]'::jsonb)) as x(title text,description text,objective_type text,target integer,verification_mode text,display_order integer,mission_category text,difficulty text,mission_period text,bpxp_reward integer);
  insert into public.limited_time_event_pass_rewards(event_id,level,objective_id,reward_type,reward_value,reward_config,pass_track,required_bpxp)
  select p_event_id,x.level,null,x.reward_type,coalesce(x.reward_value,''),coalesce(x.reward_config,'{}'::jsonb),x.pass_track,coalesce(x.required_bpxp,0)
  from jsonb_to_recordset(coalesce(p_rewards,'[]'::jsonb)) as x(level smallint,reward_type text,reward_value text,reward_config jsonb,pass_track text,required_bpxp integer);
  select count(*) into v_objective_count from public.limited_time_event_objectives where event_id=p_event_id and is_battle_pass_mission=true;
  select count(*) into v_reward_count from public.limited_time_event_pass_rewards where event_id=p_event_id and pass_track in ('free','paid');
  select count(*) into v_free_count from public.limited_time_event_pass_rewards where event_id=p_event_id and pass_track='free';
  select count(*) into v_paid_count from public.limited_time_event_pass_rewards where event_id=p_event_id and pass_track='paid';
  if p_publish then
    if v_objective_count<>5 then raise exception 'Publish requires exactly five missions; currently % are saved.',v_objective_count; end if;
    if not exists(select 1 from public.limited_time_event_objectives where event_id=p_event_id and is_battle_pass_mission and mission_period='daily')
       or not exists(select 1 from public.limited_time_event_objectives where event_id=p_event_id and is_battle_pass_mission and mission_period='weekly') then
      raise exception 'Include at least one daily mission and one weekly mission';
    end if;
    if v_reward_count<>16 or v_free_count<>8 or v_paid_count<>8 then raise exception 'Publish requires 8 free and 8 paid rewards (free: %, paid: %).',v_free_count,v_paid_count; end if;
    if exists(select 1 from public.limited_time_event_pass_rewards where event_id=p_event_id and pass_track in ('free','paid') and length(trim(reward_value))=0) then raise exception 'Every Battle Pass level needs a reward value before publishing'; end if;
    if exists(select 1 from public.limited_time_event_pass_rewards where event_id=p_event_id and reward_type='avatar' and jsonb_array_length(coalesce(reward_config->'choices','[]'::jsonb))<>2) then raise exception 'Avatar rewards must include exactly two avatar variant choices'; end if;
    select count(*) into v_avatar_count from public.limited_time_event_rewards r join public.avatar_characters c on c.slug=r.character_slug where r.event_id=p_event_id and c.event_id=p_event_id;
    if v_avatar_count<>1 then raise exception 'Upload and save the event-exclusive avatar artwork before publishing'; end if;
    update public.limited_time_events set status='published',updated_at=now() where id=p_event_id;
  else
    update public.limited_time_events set status='draft',updated_at=now() where id=p_event_id;
  end if;
  return jsonb_build_object('success',true,'event_id',p_event_id,'published',p_publish,'missions_saved',v_objective_count,'free_rewards_saved',v_free_count,'paid_rewards_saved',v_paid_count);
end;
$function$;
revoke all on function public.save_limited_event_configuration(uuid,jsonb,jsonb,boolean) from public,anon;
grant execute on function public.save_limited_event_configuration(uuid,jsonb,jsonb,boolean) to authenticated;
