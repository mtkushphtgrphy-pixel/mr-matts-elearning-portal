-- Study Studio: persistent student Brain Dump maps, capped AI guidance,
-- and the RkBot 1,000-achievement unlock milestone.

create table if not exists public.student_brain_dump_maps (
  id uuid primary key default gen_random_uuid(),
  student_id uuid not null references public.profiles(id) on delete cascade,
  grade smallint not null check (grade in (9,11)),
  subject text not null check (subject in ('biology','chemistry')),
  unit text not null check (length(trim(unit)) between 1 and 100),
  graph jsonb not null default '{"nodes":[],"links":[]}'::jsonb check (jsonb_typeof(graph)='object'),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(student_id,subject,unit)
);
create index if not exists student_brain_dump_maps_student_idx
  on public.student_brain_dump_maps(student_id,updated_at desc);
alter table public.student_brain_dump_maps enable row level security;
drop policy if exists "Students manage own brain dump maps" on public.student_brain_dump_maps;
create policy "Students manage own brain dump maps" on public.student_brain_dump_maps
  for all to authenticated
  using (student_id=auth.uid() and exists (
    select 1 from public.profiles p where p.id=auth.uid()
      and p.role='student'::public.user_role and p.grade=student_brain_dump_maps.grade
  ))
  with check (student_id=auth.uid() and exists (
    select 1 from public.profiles p where p.id=auth.uid()
      and p.role='student'::public.user_role and p.grade=student_brain_dump_maps.grade
  ));
grant select,insert,update,delete on public.student_brain_dump_maps to authenticated;

create table if not exists public.student_brain_dump_ai_usage (
  student_id uuid not null references public.profiles(id) on delete cascade,
  usage_day date not null default (now() at time zone 'Asia/Phnom_Penh')::date,
  request_count smallint not null default 0 check (request_count between 0 and 5),
  primary key(student_id,usage_day)
);
alter table public.student_brain_dump_ai_usage enable row level security;
revoke all on public.student_brain_dump_ai_usage from anon,authenticated;
grant select,insert,update on public.student_brain_dump_ai_usage to authenticated;

create or replace function public.consume_brain_dump_ai_request()
returns integer language plpgsql security definer set search_path=public,auth as $$
declare v_count integer;
begin
  if auth.uid() is null then raise exception 'Sign in to use Brain Dump guidance.'; end if;
  if not exists(select 1 from public.profiles where id=auth.uid() and role='student'::public.user_role and grade in (9,11)) then
    raise exception 'Only enrolled students can use Brain Dump guidance.';
  end if;
  insert into public.student_brain_dump_ai_usage(student_id,usage_day,request_count)
  values(auth.uid(),(now() at time zone 'Asia/Phnom_Penh')::date,1)
  on conflict(student_id,usage_day) do update
    set request_count=public.student_brain_dump_ai_usage.request_count+1
    where public.student_brain_dump_ai_usage.request_count<5
  returning request_count into v_count;
  if v_count is null then raise exception 'You have reached today’s Brain Dump AI guidance limit (5 requests).'; end if;
  return v_count;
end;
$$;
revoke all on function public.consume_brain_dump_ai_request() from public,anon;
grant execute on function public.consume_brain_dump_ai_request() to authenticated;

update public.avatar_characters set unlock_achievement_count=1000 where slug='rkbot';

create or replace function public.grant_rkbot_at_1000_achievements()
returns trigger language plpgsql security definer set search_path=public as $$
declare v_count integer;
begin
  if new.unlocked_at is null then return new; end if;
  select count(*)::integer into v_count from public.student_achievements
    where student_id=new.student_id and unlocked_at is not null;
  if v_count>=1000 then
    insert into public.student_unlocked_characters(student_id,character_slug,source_achievement_slug)
    values(new.student_id,'rkbot',new.achievement_slug)
    on conflict(student_id,character_slug) do nothing;
    insert into public.student_unlocked_character_variants(student_id,variant_slug,source)
    select new.student_id,v.slug,'legacy'
    from public.avatar_character_variants v
    where v.character_slug='rkbot' and v.is_active=true
    on conflict(student_id,variant_slug) do nothing;
  end if;
  return new;
end;
$$;
drop trigger if exists trg_grant_rkbot_at_1000_achievements on public.student_achievements;
create trigger trg_grant_rkbot_at_1000_achievements
after insert or update of unlocked_at on public.student_achievements
for each row execute function public.grant_rkbot_at_1000_achievements();

insert into public.student_unlocked_characters(student_id,character_slug,source_achievement_slug)
select student_id,'rkbot',min(achievement_slug) from public.student_achievements
where unlocked_at is not null group by student_id having count(*)>=1000
on conflict(student_id,character_slug) do nothing;
insert into public.student_unlocked_character_variants(student_id,variant_slug,source)
select s.student_id,v.slug,'legacy'
from (select student_id from public.student_achievements where unlocked_at is not null group by student_id having count(*)>=1000) s
cross join public.avatar_character_variants v
where v.character_slug='rkbot' and v.is_active=true
on conflict(student_id,variant_slug) do nothing;

-- Keep the RkBot milestone count aligned with the student's visible,
-- grade-scoped achievement catalogue (shared + their own grade only).
create or replace function public.grant_rkbot_at_1000_achievements()
returns trigger language plpgsql security definer set search_path=public as $$
declare v_count integer;
begin
  if new.unlocked_at is null then return new; end if;
  select count(*)::integer into v_count
  from public.student_achievements sa
  join public.achievement_definitions d on d.slug=sa.achievement_slug
  join public.profiles p on p.id=sa.student_id
  where sa.student_id=new.student_id and sa.unlocked_at is not null
    and d.condition_type<>'legacy_mastered_topics'
    and (d.grade_scope='shared' or d.grade_scope=p.grade::text)
    and p.role='student'::public.user_role;
  if v_count>=1000 then
    insert into public.student_unlocked_characters(student_id,character_slug,source_achievement_slug)
    values(new.student_id,'rkbot',new.achievement_slug)
    on conflict(student_id,character_slug) do nothing;
    insert into public.student_unlocked_character_variants(student_id,variant_slug,source)
    select new.student_id,v.slug,'legacy' from public.avatar_character_variants v
    where v.character_slug='rkbot' and v.is_active=true
    on conflict(student_id,variant_slug) do nothing;
  end if;
  return new;
end;
$$;
insert into public.student_unlocked_characters(student_id,character_slug,source_achievement_slug)
select sa.student_id,'rkbot',min(sa.achievement_slug)
from public.student_achievements sa
join public.achievement_definitions d on d.slug=sa.achievement_slug
join public.profiles p on p.id=sa.student_id
where sa.unlocked_at is not null and d.condition_type<>'legacy_mastered_topics'
  and (d.grade_scope='shared' or d.grade_scope=p.grade::text)
  and p.role='student'::public.user_role
group by sa.student_id having count(*)>=1000
on conflict(student_id,character_slug) do nothing;
insert into public.student_unlocked_character_variants(student_id,variant_slug,source)
select s.student_id,v.slug,'legacy'
from (
  select sa.student_id from public.student_achievements sa
  join public.achievement_definitions d on d.slug=sa.achievement_slug
  join public.profiles p on p.id=sa.student_id
  where sa.unlocked_at is not null and d.condition_type<>'legacy_mastered_topics'
    and (d.grade_scope='shared' or d.grade_scope=p.grade::text)
    and p.role='student'::public.user_role
  group by sa.student_id having count(*)>=1000
) s cross join public.avatar_character_variants v
where v.character_slug='rkbot' and v.is_active=true
on conflict(student_id,variant_slug) do nothing;
