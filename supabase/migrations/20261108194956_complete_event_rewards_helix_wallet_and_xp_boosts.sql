-- Chunk 5: complete event reward delivery, Helix wallet, and timed XP boosts.

create table if not exists public.student_helix_accounts (
  student_id uuid primary key references public.profiles(id) on delete cascade,
  balance bigint not null default 0 check (balance >= 0),
  lifetime_earned bigint not null default 0 check (lifetime_earned >= 0),
  updated_at timestamptz not null default now()
);
create table if not exists public.student_helix_ledger (
  id uuid primary key default gen_random_uuid(),
  student_id uuid not null references public.profiles(id) on delete cascade,
  source_type text not null check (source_type in ('event_reward','teacher_adjustment','system_adjustment')),
  source_key text not null,
  amount integer not null check (amount > 0),
  details jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  unique (student_id, source_key)
);
alter table public.student_helix_accounts enable row level security;
alter table public.student_helix_ledger enable row level security;
revoke all on public.student_helix_accounts from anon, authenticated;
revoke all on public.student_helix_ledger from anon, authenticated;

alter table public.student_xp_boosts add column if not exists exclude_achievement_xp boolean not null default true;
create index if not exists student_xp_boosts_active_student_idx on public.student_xp_boosts (student_id, starts_at, ends_at);

create or replace function public.enforce_event_helix_reward_cap()
returns trigger language plpgsql set search_path = public, pg_temp
as $function$
declare v_cap integer; v_existing integer; v_amount integer;
begin
  if new.reward_type <> 'helix' then return new; end if;
  if coalesce(new.reward_value, '') !~ '^[0-9]+$' then raise exception 'Helix reward quantity must be a positive whole number'; end if;
  v_amount := new.reward_value::integer;
  if v_amount < 1 then raise exception 'Helix reward quantity must be at least 1'; end if;
  select case when new.pass_track = 'free' then free_helix_cap when new.pass_track = 'paid' then paid_helix_cap else 0 end
    into v_cap from public.limited_time_events where id = new.event_id;
  if not found then raise exception 'Event not found for Helix reward'; end if;
  select coalesce(sum(reward_value::integer), 0) into v_existing
  from public.limited_time_event_pass_rewards
  where event_id = new.event_id and pass_track = new.pass_track and reward_type = 'helix' and id is distinct from new.id;
  if v_existing + v_amount > coalesce(v_cap, 0) then
    raise exception 'Helix rewards exceed the % track cap of %', new.pass_track, coalesce(v_cap, 0);
  end if;
  return new;
end;
$function$;
drop trigger if exists trg_enforce_event_helix_reward_cap on public.limited_time_event_pass_rewards;
create trigger trg_enforce_event_helix_reward_cap
before insert or update of event_id, pass_track, reward_type, reward_value
on public.limited_time_event_pass_rewards for each row execute function public.enforce_event_helix_reward_cap();

create or replace function public._apply_student_xp(p_student_id uuid,p_source_type text,p_source_key text,p_xp integer,p_details jsonb default '{}'::jsonb)
returns boolean language plpgsql security definer set search_path = public, pg_temp
as $function$
declare v_inserted integer; v_awarded_xp integer; v_details jsonb := coalesce(p_details, '{}'::jsonb); v_multiplier numeric := 1;
begin
  if p_student_id is null or p_source_key is null or length(trim(p_source_key)) = 0 then raise exception 'A student and unique XP source are required'; end if;
  if p_xp is null or p_xp <= 0 then return false; end if;
  if p_source_type not in ('quiz','exam','flashcard','achievement','customization','teacher_adjustment','event_reward','daily_login','daily_streak','recovery') then raise exception 'Unsupported XP source'; end if;
  if not exists(select 1 from public.profiles p where p.id=p_student_id and p.role::text='student' and p.grade in (9,11)) then raise exception 'Eligible student profile not found'; end if;
  if coalesce(v_details->>'skip_double_xp','false') <> 'true' then
    select max(b.multiplier) into v_multiplier from public.student_xp_boosts b
    where b.student_id=p_student_id and now() >= b.starts_at and now() < b.ends_at
      and not (p_source_type='achievement' and b.exclude_achievement_xp);
    v_multiplier := coalesce(v_multiplier, 1);
  end if;
  v_awarded_xp := greatest(1, round(p_xp * v_multiplier)::integer);
  if v_multiplier > 1 then v_details := v_details || jsonb_build_object('base_xp',p_xp,'xp_multiplier',v_multiplier); end if;
  insert into public.student_xp_accounts(student_id) values(p_student_id) on conflict(student_id) do nothing;
  insert into public.student_xp_ledger(student_id,source_type,source_key,xp_awarded,details)
  values(p_student_id,p_source_type,p_source_key,v_awarded_xp,v_details)
  on conflict(student_id,source_type,source_key) do nothing;
  get diagnostics v_inserted = row_count;
  if v_inserted = 0 then return false; end if;
  update public.student_xp_accounts set total_xp=total_xp+v_awarded_xp,updated_at=now() where student_id=p_student_id;
  return true;
end;
$function$;

create or replace function public.get_my_lootbox_status()
returns jsonb language plpgsql security definer set search_path = public, pg_temp
as $function$
declare v_uid uuid := auth.uid(); v_balance bigint; v_total bigint; v_owned jsonb; v_inventory jsonb;
  v_free_claimed boolean; v_next_free timestamptz; v_helix_balance bigint; v_active_boosts jsonb;
begin
  if v_uid is null then raise exception 'Authentication required'; end if;
  if not exists(select 1 from public.profiles where id=v_uid and role::text='student') then raise exception 'Student access required'; end if;
  select coalesce(xp_balance,0),coalesce(total_xp,0) into v_balance,v_total from public.student_xp_accounts where student_id=v_uid;
  select coalesce(jsonb_agg(variant_slug),'[]'::jsonb) into v_owned from public.student_unlocked_character_variants where student_id=v_uid;
  select coalesce(jsonb_object_agg(chest_slug,quantity) filter(where quantity>0),'{}'::jsonb) into v_inventory from public.student_lootbox_inventory where student_id=v_uid;
  select max(created_at)+interval '24 hours' into v_next_free from public.student_lootbox_openings where student_id=v_uid and chest_slug='free';
  v_free_claimed := v_next_free is not null and now() < v_next_free;
  select coalesce(balance,0) into v_helix_balance from public.student_helix_accounts where student_id=v_uid;
  select coalesce(jsonb_agg(jsonb_build_object('multiplier',multiplier,'starts_at',starts_at,'ends_at',ends_at) order by ends_at desc),'[]'::jsonb)
    into v_active_boosts from public.student_xp_boosts where student_id=v_uid and now() >= starts_at and now() < ends_at;
  return jsonb_build_object('xp_balance',coalesce(v_balance,0),'xp_total',coalesce(v_total,0),
    'owned_variants',coalesce(v_owned,'[]'::jsonb),'chest_inventory',coalesce(v_inventory,'{}'::jsonb),
    'free_claimed',coalesce(v_free_claimed,false),'free_available_at',v_next_free,
    'helix_balance',coalesce(v_helix_balance,0),'active_xp_boosts',coalesce(v_active_boosts,'[]'::jsonb));
end;
$function$;

create or replace function public.claim_limited_event_pass_reward(
  p_event_id uuid,p_level smallint,p_pass_track text,p_bonus_choice text default null,p_avatar_gender text default null
)
returns jsonb language plpgsql security definer set search_path = public, pg_temp
as $function$
declare
  v_uid uuid := auth.uid(); v_event public.limited_time_events%rowtype; v_progress public.student_event_pass_progress%rowtype;
  v_reward public.limited_time_event_pass_rewards%rowtype; v_levels integer; v_completion integer; v_available integer;
  v_bonus_interval integer; v_bonus_index integer; v_required integer; v_value text; v_type text; v_character text;
  v_variant public.avatar_character_variants%rowtype; v_xp integer; v_chest text; v_duration integer; v_multiplier numeric;
  v_helix integer; v_helix_ledger_id uuid; v_helix_balance bigint;
begin
  if v_uid is null then raise exception 'Authentication required'; end if;
  if p_pass_track not in ('free','paid') then raise exception 'Invalid pass track'; end if;
  if p_level is null or p_level < 1 then raise exception 'Invalid pass level'; end if;
  if not exists(select 1 from public.profiles where id=v_uid and role::text='student' and grade in (9,11)) then raise exception 'Student access required'; end if;
  select e.* into v_event from public.limited_time_events e join public.profiles p on p.id=v_uid
  where e.id=p_event_id and e.status='published' and (e.grade_scope='shared' or e.grade_scope=p.grade::text) for update of e;
  if not found then raise exception 'This event reward is not available to your grade'; end if;
  if now() < v_event.starts_at then raise exception 'This event has not started yet'; end if;
  if now() > v_event.ends_at then raise exception 'This event has ended'; end if;
  select * into v_progress from public.student_event_pass_progress where event_id=p_event_id and student_id=v_uid for update;
  if not found then raise exception 'Earn BPXP in this event before claiming rewards'; end if;
  if p_pass_track='paid' and v_progress.paid_pass_status <> 'active' then raise exception 'Premium Pass is not active on this account'; end if;
  v_levels := coalesce((v_event.pass_config->>'levels')::integer,0);
  v_completion := coalesce((v_event.pass_config->>'completion_bpxp')::integer,v_levels*1000);
  v_available := coalesce((v_event.pass_config->>'available_bpxp')::integer,v_completion);
  v_bonus_interval := greatest(1,coalesce(nullif(v_event.pass_config->>'bonus_interval_bpxp','')::integer,600));
  if v_levels < 1 then raise exception 'This event has no valid Battle Pass configuration'; end if;

  if p_level <= v_levels then
    select * into v_reward from public.limited_time_event_pass_rewards where event_id=p_event_id and pass_track=p_pass_track and level=p_level;
    if not found then raise exception 'This level has no configured reward'; end if;
    v_required := coalesce(v_reward.required_bpxp,p_level*1000);
    if v_progress.total_bpxp < v_required then raise exception 'You need % BPXP to claim this level',v_required; end if;
    v_type := v_reward.reward_type; v_value := v_reward.reward_value;
    if p_level=v_levels then
      if v_type <> 'avatar' then raise exception 'Final level avatar reward is not configured'; end if;
      select character_slug into v_character from public.limited_time_event_rewards where event_id=p_event_id limit 1;
      if v_character is null or coalesce(p_avatar_gender,'') not in ('male','female') then raise exception 'Choose a valid avatar variant'; end if;
      select * into v_variant from public.avatar_character_variants where character_slug=v_character and variant_code=p_avatar_gender and is_active;
      if not found then raise exception 'Selected avatar variant is unavailable'; end if;
    elsif v_type='avatar' then raise exception 'Avatar can only be claimed at the final level'; end if;
  else
    v_bonus_index := p_level-v_levels; v_required := v_completion+(v_bonus_index*v_bonus_interval);
    if v_progress.total_bpxp < v_required then raise exception 'You need % BPXP to claim this bonus reward',v_required; end if;
    if coalesce(p_bonus_choice,'') not in ('chest','xp') then raise exception 'Choose one bonus reward'; end if;
    if p_pass_track='free' then v_chest:='basic';v_xp:=4000; else v_chest:='gold';v_xp:=7500; end if;
    if p_bonus_choice='chest' then v_type:='lootbox';v_value:=v_chest; else v_type:='xp';v_value:=v_xp::text; end if;
  end if;

  insert into public.student_event_pass_reward_claims(event_id,student_id,level,reward_type,reward_value,selected_variant_slug,reward_payload,pass_track)
  values(p_event_id,v_uid,p_level,v_type,v_value,
    case when p_level=v_levels and p_level<=v_levels then v_variant.slug else null end,
    case when p_level=v_levels and p_level<=v_levels then jsonb_build_object('gender',p_avatar_gender,'variant_slug',v_variant.slug)
      when p_level>v_levels then jsonb_build_object('bonus_choice',p_bonus_choice,'required_bpxp',v_required)
      else coalesce(v_reward.reward_config,'{}'::jsonb) end,p_pass_track);

  if p_level=v_levels and p_level<=v_levels then
    insert into public.student_unlocked_characters(student_id,character_slug,source_achievement_slug) values(v_uid,v_character,null)
    on conflict(student_id,character_slug) do nothing;
    insert into public.student_unlocked_character_variants(student_id,variant_slug,source)
    values(v_uid,v_variant.slug,'limited_event') on conflict(student_id,variant_slug) do nothing;
  elsif v_type='xp' then
    perform public._apply_student_xp(v_uid,'event_reward','event-pass:'||p_event_id||':'||p_pass_track||':'||p_level,
      greatest(1,least(10000,coalesce(nullif(v_value,'')::integer,50))),
      jsonb_build_object('event_id',p_event_id,'event_pass_level',p_level,'skip_double_xp',true,'exclude_bpxp_conversion',true));
  elsif v_type='lootbox' then
    if not exists(select 1 from public.avatar_lootbox_catalog where chest_slug=v_value and is_active) then raise exception 'Configured chest is unavailable'; end if;
    insert into public.student_lootbox_inventory(student_id,chest_slug,quantity,updated_at) values(v_uid,v_value,1,now())
    on conflict(student_id,chest_slug) do update set quantity=public.student_lootbox_inventory.quantity+1,updated_at=now();
  elsif v_type='avatar_frame' then
    if not exists(select 1 from public.avatar_frames where slug=v_value and is_active) then raise exception 'Configured frame is unavailable'; end if;
    insert into public.student_unlocked_avatar_frames(student_id,frame_slug,source)
    values(v_uid,v_value,'event:'||p_event_id||':'||p_pass_track||':'||p_level) on conflict(student_id,frame_slug) do nothing;
  elsif v_type in ('double_xp','xp_boost') then
    if coalesce(v_value,'') !~ '^[0-9]+$' and coalesce(v_reward.reward_config->>'duration_minutes','') !~ '^[0-9]+$' then
      raise exception 'XP boost duration must be a number of minutes';
    end if;
    v_duration := greatest(15,least(720,coalesce(nullif(v_value,'')::integer,nullif(v_reward.reward_config->>'duration_minutes','')::integer,180)));
    v_multiplier := greatest(1.01,least(5,coalesce(nullif(v_reward.reward_config->>'multiplier','')::numeric,2)));
    insert into public.student_xp_boosts(student_id,event_id,source_level,multiplier,starts_at,ends_at,exclude_achievement_xp)
    values(v_uid,p_event_id,p_level,v_multiplier,now(),now()+make_interval(mins=>v_duration),
      coalesce(v_reward.reward_config->>'excludes_achievement_xp','true') <> 'false')
    on conflict(student_id,event_id,source_level) do nothing;
  elsif v_type='helix' then
    if coalesce(v_value,'') !~ '^[0-9]+$' then raise exception 'Helix reward quantity must be a positive whole number'; end if;
    v_helix := v_value::integer;
    if v_helix < 1 or v_helix > 25 then raise exception 'Helix reward quantity is outside the allowed range'; end if;
    insert into public.student_helix_ledger(student_id,source_type,source_key,amount,details)
    values(v_uid,'event_reward','event:'||p_event_id::text||':'||p_pass_track||':level:'||p_level::text,v_helix,
      jsonb_build_object('event_id',p_event_id,'pass_track',p_pass_track,'level',p_level))
    on conflict(student_id,source_key) do nothing returning id into v_helix_ledger_id;
    if v_helix_ledger_id is null then raise exception 'This Helix reward has already been delivered'; end if;
    insert into public.student_helix_accounts(student_id,balance,lifetime_earned,updated_at)
    values(v_uid,v_helix,v_helix,now())
    on conflict(student_id) do update set balance=public.student_helix_accounts.balance+excluded.balance,
      lifetime_earned=public.student_helix_accounts.lifetime_earned+excluded.lifetime_earned,updated_at=now();
  else
    raise exception 'Unsupported event pass reward type: %',v_type;
  end if;

  select coalesce(balance,0) into v_helix_balance from public.student_helix_accounts where student_id=v_uid;
  return jsonb_build_object('success',true,'level',p_level,'track',p_pass_track,'reward_type',v_type,'reward_value',v_value,
    'required_bpxp',v_required,'helix_balance',coalesce(v_helix_balance,0));
end;
$function$;
