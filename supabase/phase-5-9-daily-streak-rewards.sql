-- Mr. Matt's eLearning Portal 2.0
-- Phase 5.9: +50 daily login bonus; streak requires 200 total XP earned that day.
begin;

alter table public.student_xp_ledger drop constraint if exists student_xp_ledger_source_type_check;
alter table public.student_xp_ledger add constraint student_xp_ledger_source_type_check
check (source_type in ('quiz','exam','flashcard','achievement','customization','teacher_adjustment','daily_streak','daily_login'));

create table if not exists public.student_daily_streak_claims (
  student_id uuid not null references public.profiles(id) on delete cascade,
  local_date date not null,
  streak_count integer not null check (streak_count > 0),
  xp_awarded integer not null default 0 check (xp_awarded = 0),
  created_at timestamptz not null default now(),
  primary key (student_id, local_date)
);
alter table public.student_daily_streak_claims alter column xp_awarded set default 0;
alter table public.student_daily_streak_claims drop constraint if exists student_daily_streak_claims_xp_awarded_check;
-- Convert historical auto-reward records into zero-XP streak qualification markers.
update public.student_daily_streak_claims set xp_awarded = 0 where xp_awarded <> 0;
alter table public.student_daily_streak_claims add constraint student_daily_streak_claims_xp_awarded_check check (xp_awarded = 0);
alter table public.student_daily_streak_claims enable row level security;
revoke all on public.student_daily_streak_claims from anon, authenticated;

create or replace function public._apply_student_xp(
  p_student_id uuid, p_source_type text, p_source_key text,
  p_xp integer, p_details jsonb default '{}'::jsonb
)
returns boolean language plpgsql security definer
set search_path = public, pg_temp
as $$
declare v_inserted integer;
begin
  if p_student_id is null or p_source_key is null or length(trim(p_source_key)) = 0 then
    raise exception 'A student and unique XP source are required';
  end if;
  if p_xp is null or p_xp <= 0 then return false; end if;
  if p_source_type not in ('quiz','exam','flashcard','achievement','customization','teacher_adjustment','daily_streak','daily_login') then
    raise exception 'Unsupported XP source';
  end if;
  if not exists (select 1 from public.profiles p where p.id=p_student_id and p.role::text='student' and p.grade in (9,11)) then
    raise exception 'Eligible student profile not found';
  end if;
  insert into public.student_xp_accounts(student_id) values(p_student_id) on conflict(student_id) do nothing;
  insert into public.student_xp_ledger(student_id,source_type,source_key,xp_awarded,details)
  values(p_student_id,p_source_type,p_source_key,p_xp,coalesce(p_details,'{}'::jsonb))
  on conflict(student_id,source_type,source_key) do nothing;
  get diagnostics v_inserted=row_count;
  if v_inserted=0 then return false; end if;
  update public.student_xp_accounts set total_xp=total_xp+p_xp,updated_at=now() where student_id=p_student_id;
  return true;
end;
$$;
revoke all on function public._apply_student_xp(uuid,text,text,integer,jsonb) from public,anon,authenticated;

create or replace function public.claim_daily_streak_reward(p_timezone text default 'Asia/Phnom_Penh')
returns jsonb language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_uid uuid:=auth.uid();
  v_today date;
  v_start timestamptz;
  v_end timestamptz;
  v_streak integer;
  v_yesterday_streak integer;
  v_daily_xp integer:=0;
  v_login_awarded boolean:=false;
  v_streak_awarded boolean:=false;
  v_claimed_dates jsonb;
  v_has_today boolean:=false;
  v_has_yesterday boolean:=false;
begin
  if v_uid is null then raise exception 'You must be signed in'; end if;
  if not exists(select 1 from public.profiles where id=v_uid and role::text='student' and grade in(9,11)) then
    raise exception 'Eligible student profile not found';
  end if;
  if p_timezone is null or not exists(select 1 from pg_timezone_names where name=p_timezone) then
    raise exception 'A valid IANA time zone is required';
  end if;
  v_today := (now() at time zone p_timezone)::date;
  v_start := v_today::timestamp at time zone p_timezone;
  v_end := (v_today+1)::timestamp at time zone p_timezone;
  perform pg_advisory_xact_lock(hashtextextended(v_uid::text,0));

  v_login_awarded := public._apply_student_xp(
    v_uid,'daily_login',v_today::text,50,
    jsonb_build_object('reward','daily_login','local_date',v_today,'timezone',p_timezone)
  );

  select coalesce(sum(xp_awarded),0)::integer into v_daily_xp
  from public.student_xp_ledger
  where student_id=v_uid and created_at>=v_start and created_at<v_end;

  select streak_count into v_streak
  from public.student_daily_streak_claims where student_id=v_uid and local_date=v_today;
  v_has_today := found;

  if not v_has_today and v_daily_xp>=200 then
    select streak_count into v_yesterday_streak
    from public.student_daily_streak_claims where student_id=v_uid and local_date=v_today-1;
    v_has_yesterday := found;
    v_streak := case when v_has_yesterday then v_yesterday_streak+1 else 1 end;
    insert into public.student_daily_streak_claims(student_id,local_date,streak_count,xp_awarded)
    values(v_uid,v_today,v_streak,0) on conflict(student_id,local_date) do nothing;
    v_streak_awarded := found;
    if not v_streak_awarded then
      select streak_count into v_streak from public.student_daily_streak_claims
      where student_id=v_uid and local_date=v_today;
    end if;
  end if;

  if v_streak is null then
    select streak_count into v_streak from public.student_daily_streak_claims
    where student_id=v_uid and local_date=v_today-1;
    if not found then v_streak:=0; end if;
  end if;

  select coalesce(jsonb_agg(local_date order by local_date),'[]'::jsonb) into v_claimed_dates
  from public.student_daily_streak_claims
  where student_id=v_uid and local_date between v_today-6 and v_today;

  return jsonb_build_object(
    'status',case when v_streak_awarded then 'streak_claimed'
      when v_has_today then 'already_claimed'
      when v_login_awarded then 'login_claimed' else 'below_target' end,
    'login_xp_awarded',case when v_login_awarded then 50 else 0 end,
    'daily_xp',v_daily_xp,'target_xp',200,
    'current_streak',coalesce(v_streak,0),'local_date',v_today,
    'claimed_dates',coalesce(v_claimed_dates,'[]'::jsonb)
  );
end;
$$;
revoke all on function public.claim_daily_streak_reward(text) from public,anon;
grant execute on function public.claim_daily_streak_reward(text) to authenticated;
commit;
