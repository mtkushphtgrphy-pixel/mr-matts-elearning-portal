-- Free event reward pass, avatar frames and timed double-XP boosts.
-- Applied directly to the connected Supabase project during implementation.

create table if not exists public.avatar_frames (
  slug text primary key,
  name text not null,
  description text not null default '',
  border_color text not null check (border_color ~ '^#[0-9A-Fa-f]{6}$'),
  glow_color text not null check (glow_color ~ '^#[0-9A-Fa-f]{6}$'),
  border_width_px smallint not null default 3 check (border_width_px between 1 and 10),
  display_order integer not null default 0,
  is_active boolean not null default true,
  created_at timestamptz not null default now()
);

insert into public.avatar_frames(slug,name,description,border_color,glow_color,border_width_px,display_order)
values
 ('event_ember','Ember Frame','A warm, forged frame from a limited event.','#D97736','#F59E0B',3,10),
 ('event_frost','Frost Frame','A cool crystalline frame from a limited event.','#7DD3FC','#38BDF8',3,20),
 ('event_royal','Royal Frame','A regal frame with a rich violet glow.','#A78BFA','#8B5CF6',4,30),
 ('event_celestial','Celestial Frame','A radiant frame reserved for special event rewards.','#F5D58A','#FBBF24',4,40)
on conflict(slug) do update set name=excluded.name,description=excluded.description,border_color=excluded.border_color,glow_color=excluded.glow_color,border_width_px=excluded.border_width_px,display_order=excluded.display_order,is_active=true;

create table if not exists public.student_unlocked_avatar_frames (
  student_id uuid not null references public.profiles(id) on delete cascade,
  frame_slug text not null references public.avatar_frames(slug),
  source text not null default 'limited_event',
  obtained_at timestamptz not null default now(),
  primary key(student_id,frame_slug)
);

alter table public.student_avatar_profiles
  add column if not exists selected_frame_slug text references public.avatar_frames(slug);

alter table public.student_xp_ledger drop constraint if exists student_xp_ledger_source_type_check;
alter table public.student_xp_ledger add constraint student_xp_ledger_source_type_check
check (source_type = any (array['quiz','exam','flashcard','achievement','customization','teacher_adjustment','event_reward','daily_login','daily_streak','recovery']));

create table if not exists public.limited_time_event_pass_rewards (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.limited_time_events(id) on delete cascade,
  level smallint not null check(level between 1 and 5),
  objective_id uuid not null references public.limited_time_event_objectives(id) on delete cascade,
  reward_type text not null check(reward_type in ('xp','lootbox','avatar_frame','double_xp')),
  reward_value text not null,
  reward_config jsonb not null default '{}'::jsonb check(jsonb_typeof(reward_config)='object'),
  created_at timestamptz not null default now(),
  unique(event_id,level),
  unique(event_id,objective_id)
);

create table if not exists public.student_event_pass_reward_claims (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.limited_time_events(id) on delete cascade,
  student_id uuid not null references public.profiles(id) on delete cascade,
  level smallint not null check(level between 1 and 6),
  reward_type text not null check(reward_type in ('xp','lootbox','avatar_frame','double_xp','avatar')),
  reward_value text,
  selected_variant_slug text references public.avatar_character_variants(slug),
  reward_payload jsonb not null default '{}'::jsonb,
  claimed_at timestamptz not null default now(),
  unique(event_id,student_id,level)
);

create table if not exists public.student_xp_boosts (
  id uuid primary key default gen_random_uuid(),
  student_id uuid not null references public.profiles(id) on delete cascade,
  event_id uuid not null references public.limited_time_events(id) on delete cascade,
  source_level smallint not null,
  multiplier numeric(4,2) not null default 2 check(multiplier > 1 and multiplier <= 5),
  starts_at timestamptz not null default now(),
  ends_at timestamptz not null,
  created_at timestamptz not null default now(),
  unique(student_id,event_id,source_level),
  check(ends_at > starts_at)
);

alter table public.avatar_frames enable row level security;
alter table public.student_unlocked_avatar_frames enable row level security;
alter table public.limited_time_event_pass_rewards enable row level security;
alter table public.student_event_pass_reward_claims enable row level security;
alter table public.student_xp_boosts enable row level security;

drop policy if exists "Authenticated users read active avatar frames" on public.avatar_frames;
create policy "Authenticated users read active avatar frames" on public.avatar_frames
for select to authenticated using (is_active=true);

drop policy if exists "Students read own unlocked avatar frames" on public.student_unlocked_avatar_frames;
create policy "Students read own unlocked avatar frames" on public.student_unlocked_avatar_frames
for select to authenticated using (student_id=(select auth.uid()));

drop policy if exists "Students read applicable event pass rewards" on public.limited_time_event_pass_rewards;
drop policy if exists "Teachers manage event pass rewards" on public.limited_time_event_pass_rewards;
drop policy if exists "Students and teachers read event pass rewards" on public.limited_time_event_pass_rewards;
drop policy if exists "Teachers insert event pass rewards" on public.limited_time_event_pass_rewards;
drop policy if exists "Teachers update event pass rewards" on public.limited_time_event_pass_rewards;
drop policy if exists "Teachers delete event pass rewards" on public.limited_time_event_pass_rewards;
create policy "Students and teachers read event pass rewards" on public.limited_time_event_pass_rewards
for select to authenticated using (
 public.is_portal_teacher() or exists(
  select 1 from public.limited_time_events e join public.profiles p on p.id=(select auth.uid())
  where e.id=event_id and e.status='published' and now() between e.starts_at and e.ends_at
   and p.role::text='student' and (e.grade_scope='shared' or e.grade_scope=p.grade::text)
 )
);
create policy "Teachers insert event pass rewards" on public.limited_time_event_pass_rewards
for insert to authenticated with check (public.is_portal_teacher());
create policy "Teachers update event pass rewards" on public.limited_time_event_pass_rewards
for update to authenticated using (public.is_portal_teacher()) with check (public.is_portal_teacher());
create policy "Teachers delete event pass rewards" on public.limited_time_event_pass_rewards
for delete to authenticated using (public.is_portal_teacher());

drop policy if exists "Students read own event pass claims" on public.student_event_pass_reward_claims;
drop policy if exists "Teachers read event pass claims" on public.student_event_pass_reward_claims;
drop policy if exists "Students and teachers read event pass claims" on public.student_event_pass_reward_claims;
create policy "Students and teachers read event pass claims" on public.student_event_pass_reward_claims
for select to authenticated using (student_id=(select auth.uid()) or public.is_portal_teacher());

grant select on public.avatar_frames,public.student_unlocked_avatar_frames,public.limited_time_event_pass_rewards,public.student_event_pass_reward_claims to authenticated;
grant select,insert,update,delete on public.limited_time_event_pass_rewards to authenticated;

-- Completion no longer automatically unlocks both gender variants.
-- Each pass reward is explicitly claimed; the final avatar claim selects one variant.
create or replace function public.grant_limited_event_rewards(p_event_id uuid,p_student_id uuid)
returns integer language plpgsql security definer set search_path=public,pg_temp as $function$
begin
  return 0;
end;
$function$;

-- All normal XP sources use this central award function. Active boosts double
-- the actual ledger award and account total; event-pass XP prizes bypass boosts.
create or replace function public._apply_student_xp(
 p_student_id uuid,p_source_type text,p_source_key text,p_xp integer,p_details jsonb default '{}'::jsonb
) returns boolean language plpgsql security definer set search_path=public,pg_temp as $function$
declare v_inserted integer;v_awarded_xp integer;v_details jsonb:=coalesce(p_details,'{}'::jsonb);v_multiplier numeric:=1;
begin
 if p_student_id is null or p_source_key is null or length(trim(p_source_key))=0 then raise exception 'A student and unique XP source are required'; end if;
 if p_xp is null or p_xp<=0 then return false; end if;
 if p_source_type not in ('quiz','exam','flashcard','achievement','customization','teacher_adjustment','event_reward','daily_login','daily_streak','recovery') then raise exception 'Unsupported XP source'; end if;
 if not exists(select 1 from public.profiles p where p.id=p_student_id and p.role::text='student' and p.grade in (9,11)) then raise exception 'Eligible student profile not found'; end if;
 if coalesce(v_details->>'skip_double_xp','false')<>'true' then
   select max(b.multiplier) into v_multiplier from public.student_xp_boosts b
   where b.student_id=p_student_id and now()>=b.starts_at and now()<b.ends_at;
   v_multiplier:=coalesce(v_multiplier,1);
 end if;
 v_awarded_xp:=greatest(1,round(p_xp*v_multiplier)::integer);
 if v_multiplier>1 then v_details:=v_details||jsonb_build_object('base_xp',p_xp,'xp_multiplier',v_multiplier); end if;
 insert into public.student_xp_accounts(student_id) values(p_student_id) on conflict(student_id) do nothing;
 insert into public.student_xp_ledger(student_id,source_type,source_key,xp_awarded,details)
 values(p_student_id,p_source_type,p_source_key,v_awarded_xp,v_details)
 on conflict(student_id,source_type,source_key) do nothing;
 get diagnostics v_inserted=row_count;
 if v_inserted=0 then return false; end if;
 update public.student_xp_accounts set total_xp=total_xp+v_awarded_xp,updated_at=now() where student_id=p_student_id;
 return true;
end;
$function$;

create or replace function public.claim_limited_event_pass_reward(p_event_id uuid,p_level smallint,p_avatar_gender text default null)
returns jsonb language plpgsql security definer set search_path=public,pg_temp as $function$
declare
 v_uid uuid:=auth.uid();v_event public.limited_time_events%rowtype;v_reward public.limited_time_event_pass_rewards%rowtype;
 v_character_slug text;v_variant public.avatar_character_variants%rowtype;v_done boolean;v_count integer;v_xp integer;v_duration integer;
begin
 if v_uid is null then raise exception 'Authentication required'; end if;
 if not exists(select 1 from public.profiles p where p.id=v_uid and p.role::text='student' and p.grade in (9,11)) then raise exception 'Student access required'; end if;
 if p_level<1 or p_level>6 then raise exception 'Invalid event pass level'; end if;
 select e.* into v_event from public.limited_time_events e join public.profiles p on p.id=v_uid
 where e.id=p_event_id and e.status='published' and (e.grade_scope='shared' or e.grade_scope=p.grade::text) for update of e;
 if not found then raise exception 'This event reward is not available to your grade'; end if;
 if now()<v_event.starts_at then raise exception 'This event has not started yet'; end if;
 if p_level between 1 and 5 then
  select * into v_reward from public.limited_time_event_pass_rewards where event_id=p_event_id and level=p_level;
  if not found then raise exception 'This level has no configured reward'; end if;
  select (case when o.verification_mode in ('automatic','both') then coalesce(sp.current_value,0)>=o.target else true end)
    and (case when o.verification_mode in ('teacher','both') then coalesce(sp.verified_value,0)>=o.target else true end)
  into v_done from public.limited_time_event_objectives o
  left join public.student_event_progress sp on sp.event_id=o.event_id and sp.objective_id=o.id and sp.student_id=v_uid
  where o.id=v_reward.objective_id and o.event_id=p_event_id;
  if coalesce(v_done,false) is not true then raise exception 'Complete the mission for LVL % before claiming its reward',p_level; end if;
 else
  select count(*) into v_count from public.limited_time_event_objectives o
  left join public.student_event_progress sp on sp.event_id=o.event_id and sp.objective_id=o.id and sp.student_id=v_uid
  where o.event_id=p_event_id
   and (case when o.verification_mode in ('automatic','both') then coalesce(sp.current_value,0)>=o.target else true end)
   and (case when o.verification_mode in ('teacher','both') then coalesce(sp.verified_value,0)>=o.target else true end);
  if v_count<>5 then raise exception 'Complete all five missions before claiming the final avatar'; end if;
  select character_slug into v_character_slug from public.limited_time_event_rewards where event_id=p_event_id limit 1;
  if v_character_slug is null then raise exception 'The final avatar reward is not configured'; end if;
  if coalesce(p_avatar_gender,'') not in ('male','female') then raise exception 'Choose either the male or female avatar'; end if;
  select * into v_variant from public.avatar_character_variants where character_slug=v_character_slug and variant_code=p_avatar_gender and is_active=true;
  if not found then raise exception 'The selected avatar version is unavailable'; end if;
 end if;
 insert into public.student_event_pass_reward_claims(event_id,student_id,level,reward_type,reward_value,selected_variant_slug,reward_payload)
 values(p_event_id,v_uid,p_level,case when p_level=6 then 'avatar' else v_reward.reward_type end,
  case when p_level=6 then v_character_slug else v_reward.reward_value end,
  case when p_level=6 then v_variant.slug else null end,
  case when p_level=6 then jsonb_build_object('gender',p_avatar_gender,'variant_slug',v_variant.slug) else coalesce(v_reward.reward_config,'{}'::jsonb) end)
 on conflict(event_id,student_id,level) do nothing;
 if not found then raise exception 'This reward has already been claimed'; end if;
 if p_level=6 then
  insert into public.student_unlocked_characters(student_id,character_slug,source_achievement_slug) values(v_uid,v_character_slug,null)
  on conflict(student_id,character_slug) do nothing;
  insert into public.student_unlocked_character_variants(student_id,variant_slug,source) values(v_uid,v_variant.slug,'limited_event')
  on conflict(student_id,variant_slug) do nothing;
  return jsonb_build_object('success',true,'level',6,'reward_type','avatar','name',v_variant.display_name,'variant_slug',v_variant.slug,'asset_path',v_variant.asset_path);
 end if;
 case v_reward.reward_type
  when 'xp' then
   v_xp:=greatest(1,least(10000,coalesce(nullif(v_reward.reward_value,'')::integer,50)));
   perform public._apply_student_xp(v_uid,'event_reward','event-pass:'||p_event_id::text||':lvl:'||p_level,v_xp,jsonb_build_object('event_id',p_event_id,'event_level',p_level,'skip_double_xp',true,'reward_type','event_pass'));
  when 'lootbox' then
   if not exists(select 1 from public.avatar_lootbox_catalog where chest_slug=v_reward.reward_value and is_active=true) then raise exception 'The configured lootbox is unavailable'; end if;
   insert into public.student_lootbox_inventory(student_id,chest_slug,quantity,updated_at) values(v_uid,v_reward.reward_value,1,now())
   on conflict(student_id,chest_slug) do update set quantity=public.student_lootbox_inventory.quantity+1,updated_at=now();
  when 'avatar_frame' then
   if not exists(select 1 from public.avatar_frames where slug=v_reward.reward_value and is_active=true) then raise exception 'The configured avatar frame is unavailable'; end if;
   insert into public.student_unlocked_avatar_frames(student_id,frame_slug,source) values(v_uid,v_reward.reward_value,'event:'||p_event_id::text||':lvl:'||p_level)
   on conflict(student_id,frame_slug) do nothing;
  when 'double_xp' then
   v_duration:=greatest(15,least(720,coalesce(nullif(v_reward.reward_value,'')::integer,180)));
   insert into public.student_xp_boosts(student_id,event_id,source_level,multiplier,starts_at,ends_at)
   values(v_uid,p_event_id,p_level,2,now(),now()+make_interval(mins=>v_duration))
   on conflict(student_id,event_id,source_level) do nothing;
  else raise exception 'Unsupported event pass reward';
 end case;
 return jsonb_build_object('success',true,'level',p_level,'reward_type',v_reward.reward_type,'reward_value',v_reward.reward_value);
end;
$function$;

create or replace function public.set_my_avatar_frame(p_frame_slug text)
returns boolean language plpgsql security definer set search_path=public,pg_temp as $function$
declare v_uid uuid:=auth.uid();
begin
 if v_uid is null or not exists(select 1 from public.profiles where id=v_uid and role::text='student') then raise exception 'Student authentication required'; end if;
 if p_frame_slug is not null and not exists(select 1 from public.student_unlocked_avatar_frames where student_id=v_uid and frame_slug=p_frame_slug) then raise exception 'You have not unlocked that avatar frame'; end if;
 update public.student_avatar_profiles set selected_frame_slug=p_frame_slug,updated_at=now() where student_id=v_uid;
 if not found then raise exception 'Your avatar profile is not ready yet'; end if;
 return true;
end;
$function$;

create or replace function public.require_five_missions_before_event_publish()
returns trigger language plpgsql security definer set search_path=public,pg_temp as $function$
declare v_mission_count integer;v_reward_count integer;v_pass_count integer;
begin
 if new.status='published' and old.status is distinct from 'published' then
  select count(*) into v_mission_count from public.limited_time_event_objectives where event_id=new.id;
  select count(*) into v_reward_count from public.limited_time_event_rewards where event_id=new.id;
  select count(*) into v_pass_count from public.limited_time_event_pass_rewards where event_id=new.id;
  if v_mission_count<>5 then raise exception 'A limited-time event must have exactly five approved objectives.'; end if;
  if v_reward_count<1 then raise exception 'Assign an exclusive avatar reward before publishing this event.'; end if;
  if v_pass_count<>5 then raise exception 'Configure all five LVL rewards before publishing this event.'; end if;
  if jsonb_typeof(coalesce(new.theme_config,'{}'::jsonb))<>'object' then raise exception 'Event theme configuration must be a JSON object.'; end if;
 end if;
 return new;
end;
$function$;

revoke all on function public.claim_limited_event_pass_reward(uuid,smallint,text) from public,anon;
grant execute on function public.claim_limited_event_pass_reward(uuid,smallint,text) to authenticated;
revoke all on function public.set_my_avatar_frame(text) from public,anon;
grant execute on function public.set_my_avatar_frame(text) to authenticated;

-- Index the new foreign-key columns and expose only each student's own boost history.
create index if not exists limited_event_pass_rewards_objective_idx on public.limited_time_event_pass_rewards(objective_id);
create index if not exists student_event_pass_claims_student_idx on public.student_event_pass_reward_claims(student_id);
create index if not exists student_event_pass_claims_variant_idx on public.student_event_pass_reward_claims(selected_variant_slug);
create index if not exists student_unlocked_avatar_frames_frame_idx on public.student_unlocked_avatar_frames(frame_slug);
create index if not exists student_avatar_profiles_selected_frame_idx on public.student_avatar_profiles(selected_frame_slug);
create index if not exists student_xp_boosts_event_idx on public.student_xp_boosts(event_id);

drop policy if exists "Students read own XP boosts" on public.student_xp_boosts;
create policy "Students read own XP boosts" on public.student_xp_boosts
for select to authenticated using (student_id=(select auth.uid()));
grant select on public.student_xp_boosts to authenticated;

-- These are internal helpers; only security-definer functions should invoke them.
revoke all on function public._apply_student_xp(uuid,text,text,integer,jsonb) from public,anon,authenticated;
revoke all on function public.grant_limited_event_rewards(uuid,uuid) from public,anon,authenticated;
