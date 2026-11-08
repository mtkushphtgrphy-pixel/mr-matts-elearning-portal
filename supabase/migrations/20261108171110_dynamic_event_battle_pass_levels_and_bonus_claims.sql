alter table public.limited_time_events add column if not exists premium_pass_price numeric(10,2) not null default 0;
alter table public.student_event_pass_progress add column if not exists regular_xp_remainder integer not null default 0;
alter table public.student_event_pass_reward_claims drop constraint if exists student_event_pass_reward_claims_level_check;
alter table public.student_event_pass_reward_claims add constraint student_event_pass_reward_claims_level_check check(level>=1);
CREATE OR REPLACE FUNCTION public.save_limited_event_configuration(p_event_id uuid, p_objectives jsonb, p_rewards jsonb, p_publish boolean DEFAULT false)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare v_status text;v_levels integer;v_free integer;v_paid integer;v_avatar integer;
begin
 if not public.is_portal_teacher() then raise exception 'Teacher permission required'; end if;
 select status,coalesce((pass_config->>'levels')::integer,0) into v_status,v_levels
 from public.limited_time_events where id=p_event_id for update;
 if not found then raise exception 'Event not found'; end if;
 if jsonb_typeof(coalesce(p_objectives,'[]'::jsonb))<>'array' or jsonb_typeof(coalesce(p_rewards,'[]'::jsonb))<>'array' then
  raise exception 'Mission and reward data must be arrays';
 end if;
 if v_status<>'published' then
  delete from public.limited_time_event_objectives o where o.event_id=p_event_id
   and not exists(select 1 from jsonb_to_recordset(coalesce(p_objectives,'[]'::jsonb)) x(id uuid) where x.id=o.id);
 end if;
 insert into public.limited_time_event_objectives(event_id,title,description,objective_type,target,verification_mode,
  display_order,mission_category,difficulty,is_battle_pass_mission,mission_period,bpxp_reward)
 select p_event_id,x.title,coalesce(x.description,''),x.objective_type,x.target,x.verification_mode,
  coalesce(x.display_order,0),coalesce(x.mission_category,'Challenge'),coalesce(x.difficulty,'Medium'),true,
  coalesce(x.mission_period,'weekly'),coalesce(x.bpxp_reward,1000)
 from jsonb_to_recordset(coalesce(p_objectives,'[]'::jsonb)) x(
  id uuid,title text,description text,objective_type text,target integer,verification_mode text,display_order integer,
  mission_category text,difficulty text,mission_period text,bpxp_reward integer)
 where x.id is null;
 if v_status<>'published' then
  update public.limited_time_event_objectives o set title=x.title,description=coalesce(x.description,''),
   objective_type=x.objective_type,target=x.target,verification_mode=x.verification_mode,
   display_order=coalesce(x.display_order,0),mission_category=coalesce(x.mission_category,'Challenge'),
   difficulty=coalesce(x.difficulty,'Medium'),mission_period=coalesce(x.mission_period,'weekly'),
   bpxp_reward=coalesce(x.bpxp_reward,1000)
  from jsonb_to_recordset(coalesce(p_objectives,'[]'::jsonb)) x(
   id uuid,title text,description text,objective_type text,target integer,verification_mode text,display_order integer,
   mission_category text,difficulty text,mission_period text,bpxp_reward integer)
  where o.id=x.id and o.event_id=p_event_id;
 end if;
 delete from public.limited_time_event_pass_rewards where event_id=p_event_id and pass_track in ('free','paid');
 insert into public.limited_time_event_pass_rewards(event_id,level,objective_id,reward_type,reward_value,reward_config,pass_track,required_bpxp)
 select p_event_id,x.level,null,x.reward_type,coalesce(x.reward_value,''),coalesce(x.reward_config,'{}'::jsonb),x.pass_track,
  coalesce(x.required_bpxp,x.level*1000)
 from jsonb_to_recordset(coalesce(p_rewards,'[]'::jsonb)) x(
  level smallint,reward_type text,reward_value text,reward_config jsonb,pass_track text,required_bpxp integer);
 select count(*) into v_free from public.limited_time_event_pass_rewards where event_id=p_event_id and pass_track='free';
 select count(*) into v_paid from public.limited_time_event_pass_rewards where event_id=p_event_id and pass_track='paid';
 if p_publish then
  if v_levels<1 or v_levels>300 then raise exception 'Invalid dynamically calculated pass level count'; end if;
  if v_free<>v_levels or v_paid<>v_levels then
   raise exception 'Configure every level on both tracks (expected %, regular %, premium %)',v_levels,v_free,v_paid;
  end if;
  if exists(select 1 from public.limited_time_event_pass_rewards where event_id=p_event_id
    and pass_track in ('free','paid') and level=v_levels and reward_type<>'avatar') then
   raise exception 'The final Battle Pass level must be the exclusive event avatar';
  end if;
  if exists(select 1 from public.limited_time_event_pass_rewards where event_id=p_event_id
    and pass_track in ('free','paid') and level<v_levels and reward_type='avatar') then
   raise exception 'The exclusive avatar is reserved for the final level';
  end if;
  if not exists(select 1 from public.limited_time_event_objectives where event_id=p_event_id and is_battle_pass_mission and mission_period='weekly') then
   raise exception 'Add at least one weekly mission before publishing';
  end if;
  select count(*) into v_avatar from public.limited_time_event_rewards r
   join public.avatar_characters c on c.slug=r.character_slug where r.event_id=p_event_id and c.event_id=p_event_id;
  if v_avatar<>1 then raise exception 'Upload and save the event-exclusive avatar artwork before publishing'; end if;
  if exists(select 1 from public.limited_time_event_pass_rewards where event_id=p_event_id and pass_track in ('free','paid') and reward_value='') then
   raise exception 'Every level needs a reward configured before publishing';
  end if;
  update public.limited_time_events set status='published',updated_at=now() where id=p_event_id;
 end if;
 return jsonb_build_object('success',true,'event_id',p_event_id,'published',p_publish or v_status='published',
  'levels',v_levels,'free_rewards_saved',v_free,'paid_rewards_saved',v_paid);
end; $function$

CREATE OR REPLACE FUNCTION public.claim_limited_event_pass_reward(p_event_id uuid, p_level smallint, p_pass_track text, p_bonus_choice text DEFAULT NULL::text, p_avatar_gender text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
 v_uid uuid:=auth.uid();v_event public.limited_time_events%rowtype;v_progress public.student_event_pass_progress%rowtype;
 v_reward public.limited_time_event_pass_rewards%rowtype;v_levels integer;v_completion integer;v_available integer;
 v_bonus_index integer;v_required integer;v_value text;v_type text;v_character text;v_variant public.avatar_character_variants%rowtype;
 v_xp integer;v_chest text;
begin
 if v_uid is null then raise exception 'Authentication required'; end if;
 if p_pass_track not in ('free','paid') then raise exception 'Invalid pass track'; end if;
 if not exists(select 1 from public.profiles where id=v_uid and role::text='student' and grade in (9,11)) then raise exception 'Student access required'; end if;
 select e.* into v_event from public.limited_time_events e join public.profiles p on p.id=v_uid
  where e.id=p_event_id and e.status='published' and (e.grade_scope='shared' or e.grade_scope=p.grade::text)
  for update of e;
 if not found then raise exception 'This event reward is not available to your grade'; end if;
 if now()<v_event.starts_at then raise exception 'This event has not started yet'; end if;
 if now()>v_event.ends_at then raise exception 'This event has ended'; end if;
 select * into v_progress from public.student_event_pass_progress where event_id=p_event_id and student_id=v_uid for update;
 if not found then raise exception 'Earn BPXP in this event before claiming rewards'; end if;
 if p_pass_track='paid' and v_progress.paid_pass_status<>'active' then raise exception 'Premium Pass is not active on this account'; end if;
 v_levels:=coalesce((v_event.pass_config->>'levels')::integer,0);
 v_completion:=coalesce((v_event.pass_config->>'completion_bpxp')::integer,v_levels*1000);
 v_available:=coalesce((v_event.pass_config->>'available_bpxp')::integer,v_completion);
 if v_levels<1 then raise exception 'This event has no valid Battle Pass configuration'; end if;
 if p_level<=v_levels then
  select * into v_reward from public.limited_time_event_pass_rewards
   where event_id=p_event_id and pass_track=p_pass_track and level=p_level;
  if not found then raise exception 'This level has no configured reward'; end if;
  v_required:=coalesce(v_reward.required_bpxp,p_level*1000);
  if v_progress.total_bpxp<v_required then raise exception 'You need % BPXP to claim this level',v_required; end if;
  v_type:=v_reward.reward_type;v_value:=v_reward.reward_value;
  if p_level=v_levels then
   if v_type<>'avatar' then raise exception 'Final level avatar reward is not configured'; end if;
   select character_slug into v_character from public.limited_time_event_rewards where event_id=p_event_id limit 1;
   if v_character is null or coalesce(p_avatar_gender,'') not in ('male','female') then raise exception 'Choose a valid avatar variant'; end if;
   select * into v_variant from public.avatar_character_variants where character_slug=v_character and variant_code=p_avatar_gender and is_active;
   if not found then raise exception 'Selected avatar variant is unavailable'; end if;
  elsif v_type='avatar' then raise exception 'Avatar can only be claimed at the final level'; end if;
 else
  v_bonus_index:=p_level-v_levels;
  v_required:=v_completion+(v_bonus_index*600);
  if v_required>v_available or v_progress.total_bpxp<v_required then raise exception 'You need % BPXP to claim this bonus reward',v_required; end if;
  if coalesce(p_bonus_choice,'') not in ('chest','xp') then raise exception 'Choose one bonus reward'; end if;
  if p_pass_track='free' then v_chest:='basic';v_xp:=4000;else v_chest:='gold';v_xp:=7500;end if;
  if p_bonus_choice='chest' then v_type:='lootbox';v_value:=v_chest;else v_type:='xp';v_value:=v_xp::text;end if;
 end if;
 insert into public.student_event_pass_reward_claims(event_id,student_id,level,reward_type,reward_value,selected_variant_slug,reward_payload,pass_track)
 values(p_event_id,v_uid,p_level,v_type,v_value,case when p_level=v_levels and p_level<=v_levels then v_variant.slug else null end,
  case when p_level=v_levels and p_level<=v_levels then jsonb_build_object('gender',p_avatar_gender,'variant_slug',v_variant.slug)
   when p_level>v_levels then jsonb_build_object('bonus_choice',p_bonus_choice,'required_bpxp',v_required) else coalesce(v_reward.reward_config,'{}'::jsonb) end,p_pass_track);
 if p_level=v_levels and p_level<=v_levels then
  insert into public.student_unlocked_characters(student_id,character_slug,source_achievement_slug)
   values(v_uid,v_character,null) on conflict(student_id,character_slug) do nothing;
  insert into public.student_unlocked_character_variants(student_id,variant_slug,source)
   values(v_uid,v_variant.slug,'limited_event') on conflict(student_id,variant_slug) do nothing;
 elsif v_type='xp' then
  perform public._apply_student_xp(v_uid,'event_reward','event-pass:'||p_event_id||':'||p_pass_track||':'||p_level,
   greatest(1,least(10000,coalesce(nullif(v_value,'')::integer,50))),
   jsonb_build_object('event_id',p_event_id,'event_pass_level',p_level,'skip_double_xp',true,'exclude_bpxp_conversion',true));
 elsif v_type='lootbox' then
  if not exists(select 1 from public.avatar_lootbox_catalog where chest_slug=v_value and is_active) then raise exception 'Configured chest is unavailable'; end if;
  insert into public.student_lootbox_inventory(student_id,chest_slug,quantity,updated_at)
   values(v_uid,v_value,1,now()) on conflict(student_id,chest_slug) do update set quantity=public.student_lootbox_inventory.quantity+1,updated_at=now();
 elsif v_type='avatar_frame' then
  if not exists(select 1 from public.avatar_frames where slug=v_value and is_active) then raise exception 'Configured frame is unavailable'; end if;
  insert into public.student_unlocked_avatar_frames(student_id,frame_slug,source)
   values(v_uid,v_value,'event:'||p_event_id||':'||p_pass_track||':'||p_level) on conflict(student_id,frame_slug) do nothing;
 elsif v_type='double_xp' then
  insert into public.student_xp_boosts(student_id,event_id,source_level,multiplier,starts_at,ends_at)
   values(v_uid,p_event_id,p_level,2,now(),now()+make_interval(mins=>greatest(15,least(720,coalesce(nullif(v_value,'')::integer,180)))));
 else raise exception 'Unsupported event pass reward type: %',v_type; end if;
 return jsonb_build_object('success',true,'level',p_level,'track',p_pass_track,'reward_type',v_type,'reward_value',v_value,'required_bpxp',v_required);
end; $function$

revoke all on function public.save_limited_event_configuration(uuid,jsonb,jsonb,boolean) from public,anon;
grant execute on function public.save_limited_event_configuration(uuid,jsonb,jsonb,boolean) to authenticated;
revoke all on function public.claim_limited_event_pass_reward(uuid,smallint,text,text,text) from public,anon;
grant execute on function public.claim_limited_event_pass_reward(uuid,smallint,text,text,text) to authenticated;
