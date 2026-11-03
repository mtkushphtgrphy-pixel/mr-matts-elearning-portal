-- Mr. Matt's eLearning Portal 2.0
-- Phase 5.9: server-authoritative daily +200 XP and consecutive learning streak.
-- Requires Phase 2.1 (student_xp_ledger and _apply_student_xp).
-- Re-runnable. A student can claim only once per local calendar day.

begin;

-- Extend the immutable XP ledger with the daily streak reward source.
alter table public.student_xp_ledger
  drop constraint if exists student_xp_ledger_source_type_check;

alter table public.student_xp_ledger
  add constraint student_xp_ledger_source_type_check
  check (source_type in (
    'quiz','exam','flashcard','achievement','customization',
    'teacher_adjustment','daily_streak'
  ));

create table if not exists public.student_daily_streak_claims (
  student_id uuid not null references public.profiles(id) on delete cascade,
  local_date date not null,
  streak_count integer not null check (streak_count > 0),
  xp_awarded integer not null default 200 check (xp_awarded = 200),
  created_at timestamptz not null default now(),
  primary key (student_id, local_date)
);

alter table public.student_daily_streak_claims enable row level security;
revoke all on public.student_daily_streak_claims from anon, authenticated;

create or replace function public.claim_daily_streak_reward(
  p_timezone text default 'Asia/Phnom_Penh'
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
  v_today date;
  v_yesterday_streak integer := 0;
  v_streak integer;
  v_inserted integer;
  v_claimed_dates jsonb;
begin
  if v_uid is null then
    raise exception 'You must be signed in to claim the daily reward';
  end if;

  if not exists (
    select 1 from public.profiles
    where id = v_uid and role::text = 'student' and grade in (9,11)
  ) then
    raise exception 'Eligible student profile not found';
  end if;

  if p_timezone is null or not exists (
    select 1 from pg_timezone_names where name = p_timezone
  ) then
    raise exception 'A valid IANA time zone is required';
  end if;

  v_today := (now() at time zone p_timezone)::date;

  -- Serialize simultaneous tabs/devices so only one daily claim can win.
  perform pg_advisory_xact_lock(hashtextextended(v_uid::text, 0));

  select streak_count into v_streak
  from public.student_daily_streak_claims
  where student_id = v_uid and local_date = v_today;

  if found then
    select coalesce(jsonb_agg(local_date order by local_date), '[]'::jsonb)
      into v_claimed_dates
    from public.student_daily_streak_claims
    where student_id = v_uid
      and local_date between v_today - 6 and v_today;

    return jsonb_build_object(
      'status','already_claimed',
      'xp_awarded',0,
      'current_streak',v_streak,
      'local_date',v_today,
      'claimed_dates',coalesce(v_claimed_dates,'[]'::jsonb)
    );
  end if;

  select streak_count into v_yesterday_streak
  from public.student_daily_streak_claims
  where student_id = v_uid and local_date = v_today - 1;

  v_streak := case when found then v_yesterday_streak + 1 else 1 end;

  insert into public.student_daily_streak_claims
    (student_id,local_date,streak_count,xp_awarded)
  values (v_uid,v_today,v_streak,200)
  on conflict (student_id,local_date) do nothing;

  get diagnostics v_inserted = row_count;
  if v_inserted = 0 then
    select streak_count into v_streak
    from public.student_daily_streak_claims
    where student_id=v_uid and local_date=v_today;
    return jsonb_build_object(
      'status','already_claimed','xp_awarded',0,
      'current_streak',coalesce(v_streak,1),'local_date',v_today
    );
  end if;

  -- This private writer updates both the XP ledger and XP account atomically.
  perform public._apply_student_xp(
    v_uid,
    'daily_streak',
    v_today::text,
    200,
    jsonb_build_object(
      'reward','daily_streak',
      'local_date',v_today,
      'streak_count',v_streak,
      'timezone',p_timezone
    )
  );

  select coalesce(jsonb_agg(local_date order by local_date), '[]'::jsonb)
    into v_claimed_dates
  from public.student_daily_streak_claims
  where student_id = v_uid
    and local_date between v_today - 6 and v_today;

  return jsonb_build_object(
    'status','claimed',
    'xp_awarded',200,
    'current_streak',v_streak,
    'local_date',v_today,
    'claimed_dates',coalesce(v_claimed_dates,'[]'::jsonb)
  );
end;
$$;

revoke all on function public.claim_daily_streak_reward(text) from public, anon;
grant execute on function public.claim_daily_streak_reward(text) to authenticated;

commit;

-- Behaviour:
-- * The first successful portal visit on a local date grants +200 XP and +1 streak.
-- * Further visits/tabs that date grant nothing and do not increment the streak.
-- * A claim on the day after the previous claim increments the streak.
-- * Missing one or more calendar days restarts the streak at 1.
-- * The XP ledger's unique key prevents duplicate daily awards.
