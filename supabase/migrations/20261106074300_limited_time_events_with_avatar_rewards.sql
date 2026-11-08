
-- Limited-time academic events with automatic activity tracking and teacher-reviewed work.
create table if not exists public.limited_time_events (
 id uuid primary key default gen_random_uuid(), title text not null check(length(trim(title)) between 3 and 120),
 description text not null default '', banner_url text, grade_scope text not null default 'shared' check(grade_scope in ('shared','9','11')),
 starts_at timestamptz not null, ends_at timestamptz not null, status text not null default 'draft' check(status in ('draft','published','archived')),
 created_by uuid not null references public.profiles(id) on delete restrict, created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(), check(ends_at>starts_at)
);
create table if not exists public.limited_time_event_objectives (
 id uuid primary key default gen_random_uuid(), event_id uuid not null references public.limited_time_events(id) on delete cascade,
 title text not null check(length(trim(title)) between 2 and 120), description text not null default '',
 objective_type text not null check(objective_type in ('quiz_completion','exam_completion','flashcard_reviews','topic_mastery','xp_earned','daily_participation','teacher_verified')),
 target integer not null default 1 check(target>0), verification_mode text not null default 'automatic' check(verification_mode in ('automatic','teacher','both')),
 display_order integer not null default 0, created_at timestamptz not null default now()
);
create table if not exists public.limited_time_event_rewards (
 id uuid primary key default gen_random_uuid(), event_id uuid not null references public.limited_time_events(id) on delete cascade,
 character_slug text not null references public.avatar_characters(slug) on delete restrict, created_at timestamptz not null default now(), unique(event_id,character_slug)
);
create table if not exists public.student_event_progress (
 id uuid primary key default gen_random_uuid(), event_id uuid not null references public.limited_time_events(id) on delete cascade,
 objective_id uuid not null references public.limited_time_event_objectives(id) on delete cascade,
 student_id uuid not null references public.profiles(id) on delete cascade, current_value bigint not null default 0 check(current_value>=0),
 verified_value bigint not null default 0 check(verified_value>=0), updated_at timestamptz not null default now(), unique(event_id,objective_id,student_id)
);
create table if not exists public.student_event_progress_events (
 id uuid primary key default gen_random_uuid(), event_id uuid not null references public.limited_time_events(id) on delete cascade,
 objective_id uuid not null references public.limited_time_event_objectives(id) on delete cascade,
 student_id uuid not null references public.profiles(id) on delete cascade, source_key text not null,
 amount bigint not null default 1 check(amount>0), created_at timestamptz not null default now(), unique(event_id,objective_id,student_id,source_key)
);
create table if not exists public.student_event_submissions (
 id uuid primary key default gen_random_uuid(), event_id uuid not null references public.limited_time_events(id) on delete cascade,
 objective_id uuid not null references public.limited_time_event_objectives(id) on delete cascade,
 student_id uuid not null references public.profiles(id) on delete cascade, message text not null default '', evidence_url text,
 status text not null default 'pending' check(status in ('pending','approved','rejected')), teacher_feedback text,
 reviewed_by uuid references public.profiles(id) on delete set null, reviewed_at timestamptz, created_at timestamptz not null default now()
);
create table if not exists public.student_event_reward_claims (
 id uuid primary key default gen_random_uuid(), event_id uuid not null references public.limited_time_events(id) on delete cascade,
 student_id uuid not null references public.profiles(id) on delete cascade, character_slug text not null references public.avatar_characters(slug) on delete restrict,
 claimed_at timestamptz not null default now(), unique(event_id,student_id,character_slug)
);
create index if not exists limited_time_events_status_dates_idx on public.limited_time_events(status,starts_at,ends_at);
create index if not exists limited_time_event_objectives_event_idx on public.limited_time_event_objectives(event_id,display_order);
create index if not exists student_event_progress_student_idx on public.student_event_progress(student_id,event_id);
create index if not exists student_event_submissions_status_idx on public.student_event_submissions(status,created_at);

alter table public.limited_time_events enable row level security;
alter table public.limited_time_event_objectives enable row level security;
alter table public.limited_time_event_rewards enable row level security;
alter table public.student_event_progress enable row level security;
alter table public.student_event_progress_events enable row level security;
alter table public.student_event_submissions enable row level security;
alter table public.student_event_reward_claims enable row level security;

create or replace function public.is_portal_teacher()
returns boolean language sql stable security definer set search_path=public,pg_temp
as $$ select exists(select 1 from public.profiles p where p.id=(select auth.uid()) and p.role='teacher'); $$;
revoke all on function public.is_portal_teacher() from public;
grant execute on function public.is_portal_teacher() to authenticated;

drop policy if exists "Teachers manage limited events" on public.limited_time_events;
create policy "Teachers manage limited events" on public.limited_time_events for all to authenticated using(public.is_portal_teacher()) with check(public.is_portal_teacher());
drop policy if exists "Students read published applicable events" on public.limited_time_events;
create policy "Students read published applicable events" on public.limited_time_events for select to authenticated using(status='published' and now()<ends_at and exists(select 1 from public.profiles p where p.id=(select auth.uid()) and p.role='student' and (grade_scope='shared' or grade_scope=p.grade::text)));

drop policy if exists "Teachers manage event objectives" on public.limited_time_event_objectives;
create policy "Teachers manage event objectives" on public.limited_time_event_objectives for all to authenticated using(public.is_portal_teacher()) with check(public.is_portal_teacher());
drop policy if exists "Students read applicable objectives" on public.limited_time_event_objectives;
create policy "Students read applicable objectives" on public.limited_time_event_objectives for select to authenticated using(exists(select 1 from public.limited_time_events e where e.id=event_id and e.status='published' and now()<e.ends_at and e.starts_at<=now() and exists(select 1 from public.profiles p where p.id=(select auth.uid()) and p.role='student' and (e.grade_scope='shared' or e.grade_scope=p.grade::text))));

drop policy if exists "Teachers manage event rewards" on public.limited_time_event_rewards;
create policy "Teachers manage event rewards" on public.limited_time_event_rewards for all to authenticated using(public.is_portal_teacher()) with check(public.is_portal_teacher());
drop policy if exists "Students read applicable event rewards" on public.limited_time_event_rewards;
create policy "Students read applicable event rewards" on public.limited_time_event_rewards for select to authenticated using(exists(select 1 from public.limited_time_events e where e.id=event_id and e.status='published' and exists(select 1 from public.profiles p where p.id=(select auth.uid()) and p.role='student' and (e.grade_scope='shared' or e.grade_scope=p.grade::text))));

drop policy if exists "Students read own event progress" on public.student_event_progress;
create policy "Students read own event progress" on public.student_event_progress for select to authenticated using(student_id=(select auth.uid()));
drop policy if exists "Teachers read event progress" on public.student_event_progress;
create policy "Teachers read event progress" on public.student_event_progress for select to authenticated using(public.is_portal_teacher());
drop policy if exists "Students read own event progress events" on public.student_event_progress_events;
create policy "Students read own event progress events" on public.student_event_progress_events for select to authenticated using(student_id=(select auth.uid()));
drop policy if exists "Teachers read event progress events" on public.student_event_progress_events;
create policy "Teachers read event progress events" on public.student_event_progress_events for select to authenticated using(public.is_portal_teacher());
drop policy if exists "Students submit event work" on public.student_event_submissions;
create policy "Students submit event work" on public.student_event_submissions for insert to authenticated with check(student_id=(select auth.uid()) and status='pending' and reviewed_by is null and reviewed_at is null);
drop policy if exists "Students read own event submissions" on public.student_event_submissions;
create policy "Students read own event submissions" on public.student_event_submissions for select to authenticated using(student_id=(select auth.uid()));
drop policy if exists "Teachers manage event submissions" on public.student_event_submissions;
create policy "Teachers manage event submissions" on public.student_event_submissions for all to authenticated using(public.is_portal_teacher()) with check(public.is_portal_teacher());
drop policy if exists "Students read own event reward claims" on public.student_event_reward_claims;
create policy "Students read own event reward claims" on public.student_event_reward_claims for select to authenticated using(student_id=(select auth.uid()));
drop policy if exists "Teachers read event reward claims" on public.student_event_reward_claims;
create policy "Teachers read event reward claims" on public.student_event_reward_claims for select to authenticated using(public.is_portal_teacher());

grant select,insert,update,delete on public.limited_time_events,public.limited_time_event_objectives,public.limited_time_event_rewards to authenticated;
grant select on public.student_event_progress,public.student_event_progress_events,public.student_event_submissions,public.student_event_reward_claims to authenticated;
grant insert on public.student_event_submissions to authenticated;

create or replace function public.grant_limited_event_rewards(p_event_id uuid,p_student_id uuid)
returns integer language plpgsql security definer set search_path=public,pg_temp as $$
declare v_claimed integer:=0;
begin
 if not exists(select 1 from public.limited_time_events e join public.profiles p on p.id=p_student_id where e.id=p_event_id and e.status='published' and now() between e.starts_at and e.ends_at and p.role='student' and (e.grade_scope='shared' or e.grade_scope=p.grade::text)) then return 0; end if;
 if exists(select 1 from public.limited_time_event_objectives o left join public.student_event_progress sp on sp.event_id=o.event_id and sp.objective_id=o.id and sp.student_id=p_student_id where o.event_id=p_event_id and ((o.verification_mode in('automatic','both') and coalesce(sp.current_value,0)<o.target) or (o.verification_mode in('teacher','both') and coalesce(sp.verified_value,0)<o.target))) then return 0; end if;
 with inserted as (
  insert into public.student_event_reward_claims(event_id,student_id,character_slug) select r.event_id,p_student_id,r.character_slug from public.limited_time_event_rewards r where r.event_id=p_event_id on conflict(event_id,student_id,character_slug) do nothing returning character_slug
 ), unlocks as (
  insert into public.student_unlocked_characters(student_id,character_slug,source_achievement_slug)
  select p_student_id,i.character_slug,'limited_event:'||p_event_id::text from inserted i
  where not exists(select 1 from public.student_unlocked_characters u where u.student_id=p_student_id and u.character_slug=i.character_slug) returning 1
 ) select count(*) into v_claimed from inserted;
 return v_claimed;
end; $$;

create or replace function public.record_limited_event_progress(p_student_id uuid,p_objective_type text,p_source_key text,p_amount bigint default 1)
returns integer language plpgsql security definer set search_path=public,pg_temp as $$
declare v_objective record; v_added integer:=0; v_inserted integer;
begin
 if p_student_id is null or p_amount is null or p_amount<=0 or p_source_key is null then return 0; end if;
 for v_objective in select o.id,o.event_id from public.limited_time_event_objectives o join public.limited_time_events e on e.id=o.event_id join public.profiles p on p.id=p_student_id where o.objective_type=p_objective_type and e.status='published' and now() between e.starts_at and e.ends_at and p.role='student' and (e.grade_scope='shared' or e.grade_scope=p.grade::text) and o.verification_mode in('automatic','both')
 loop
  insert into public.student_event_progress_events(event_id,objective_id,student_id,source_key,amount) values(v_objective.event_id,v_objective.id,p_student_id,p_source_key,p_amount) on conflict(event_id,objective_id,student_id,source_key) do nothing;
  get diagnostics v_inserted=row_count;
  if v_inserted>0 then
   insert into public.student_event_progress(event_id,objective_id,student_id,current_value) values(v_objective.event_id,v_objective.id,p_student_id,p_amount)
   on conflict(event_id,objective_id,student_id) do update set current_value=public.student_event_progress.current_value+excluded.current_value,updated_at=now();
   perform public.grant_limited_event_rewards(v_objective.event_id,p_student_id);v_added:=v_added+1;
  end if;
 end loop;return v_added;
end; $$;

create or replace function public.track_limited_event_quiz() returns trigger language plpgsql security definer set search_path=public,pg_temp as $$
begin if new.completed is true and (tg_op='INSERT' or old.completed is distinct from true) then perform public.record_limited_event_progress(coalesce(new.student_id,new.user_id),'quiz_completion',new.id::text,1); end if;return new;end; $$;
drop trigger if exists limited_event_quiz_completion on public.quiz_attempts;
create trigger limited_event_quiz_completion after insert or update of completed on public.quiz_attempts for each row execute function public.track_limited_event_quiz();

create or replace function public.track_limited_event_exam() returns trigger language plpgsql security definer set search_path=public,pg_temp as $$
begin if new.status in('submitted','completed','graded') and new.submitted_at is not null and (tg_op='INSERT' or old.status not in('submitted','completed','graded')) then perform public.record_limited_event_progress(new.student_id,'exam_completion',new.id::text,1);end if;return new;end; $$;
drop trigger if exists limited_event_exam_completion on public.exam_attempts;
create trigger limited_event_exam_completion after insert or update of status,submitted_at on public.exam_attempts for each row execute function public.track_limited_event_exam();

create or replace function public.track_limited_event_flashcards() returns trigger language plpgsql security definer set search_path=public,pg_temp as $$
declare v_delta bigint;begin if tg_op='INSERT' then v_delta:=greatest(1,new.occurrence_count);else v_delta:=greatest(0,new.occurrence_count-old.occurrence_count);end if;if v_delta>0 then perform public.record_limited_event_progress(new.student_id,'flashcard_reviews',new.id::text||':'||new.occurrence_count::text,v_delta);end if;return new;end; $$;
drop trigger if exists limited_event_flashcard_reviews on public.student_flashcard_reviews;
create trigger limited_event_flashcard_reviews after insert or update of occurrence_count on public.student_flashcard_reviews for each row execute function public.track_limited_event_flashcards();

create or replace function public.track_limited_event_mastery() returns trigger language plpgsql security definer set search_path=public,pg_temp as $$
begin if new.mastered_at is not null and (tg_op='INSERT' or old.mastered_at is null) then perform public.record_limited_event_progress(new.student_id,'topic_mastery',lower(trim(new.topic)),1);end if;return new;end; $$;
drop trigger if exists limited_event_topic_mastery on public.student_topic_mastery;
create trigger limited_event_topic_mastery after insert or update of mastered_at on public.student_topic_mastery for each row execute function public.track_limited_event_mastery();

create or replace function public.track_limited_event_xp() returns trigger language plpgsql security definer set search_path=public,pg_temp as $$
begin if new.xp_awarded>0 then perform public.record_limited_event_progress(new.student_id,'xp_earned',new.id::text,new.xp_awarded);end if;return new;end; $$;
drop trigger if exists limited_event_xp_earned on public.student_xp_ledger;
create trigger limited_event_xp_earned after insert on public.student_xp_ledger for each row execute function public.track_limited_event_xp();

create or replace function public.track_limited_event_daily_activity() returns trigger language plpgsql security definer set search_path=public,pg_temp as $$
begin perform public.record_limited_event_progress(new.student_id,'daily_participation',to_char(new.created_at at time zone 'Asia/Phnom_Penh','YYYY-MM-DD'),1);return new;end; $$;
drop trigger if exists limited_event_daily_activity on public.student_activity;
create trigger limited_event_daily_activity after insert on public.student_activity for each row execute function public.track_limited_event_daily_activity();

create or replace function public.submit_limited_event_work(p_event_id uuid,p_objective_id uuid,p_message text default '',p_evidence_url text default null)
returns uuid language plpgsql security definer set search_path=public,pg_temp as $$
declare v_id uuid;v_uid uuid:=auth.uid();begin
 if v_uid is null or not exists(select 1 from public.profiles where id=v_uid and role='student') then raise exception 'Student authentication required';end if;
 if not exists(select 1 from public.limited_time_events e join public.limited_time_event_objectives o on o.event_id=e.id join public.profiles p on p.id=v_uid where e.id=p_event_id and o.id=p_objective_id and o.verification_mode in('teacher','both') and e.status='published' and now() between e.starts_at and e.ends_at and (e.grade_scope='shared' or e.grade_scope=p.grade::text)) then raise exception 'This event task is not available for submission';end if;
 insert into public.student_event_submissions(event_id,objective_id,student_id,message,evidence_url) values(p_event_id,p_objective_id,v_uid,left(coalesce(p_message,''),4000),nullif(left(coalesce(p_evidence_url,''),1000),'')) returning id into v_id;return v_id;end; $$;

create or replace function public.review_limited_event_submission(p_submission_id uuid,p_approved boolean,p_feedback text default null)
returns boolean language plpgsql security definer set search_path=public,pg_temp as $$
declare v_sub public.student_event_submissions%rowtype;begin
 if not public.is_portal_teacher() then raise exception 'Teacher permission required';end if;
 select * into v_sub from public.student_event_submissions where id=p_submission_id for update;
 if not found then raise exception 'Submission not found';end if;if v_sub.status<>'pending' then return false;end if;
 update public.student_event_submissions set status=case when p_approved then 'approved' else 'rejected' end,teacher_feedback=left(coalesce(p_feedback,''),2000),reviewed_by=auth.uid(),reviewed_at=now() where id=p_submission_id;
 if p_approved then
  insert into public.student_event_progress_events(event_id,objective_id,student_id,source_key,amount) values(v_sub.event_id,v_sub.objective_id,v_sub.student_id,'teacher_submission:'||v_sub.id::text,1) on conflict(event_id,objective_id,student_id,source_key) do nothing;
  if found then
   insert into public.student_event_progress(event_id,objective_id,student_id,verified_value) values(v_sub.event_id,v_sub.objective_id,v_sub.student_id,1)
   on conflict(event_id,objective_id,student_id) do update set verified_value=public.student_event_progress.verified_value+1,updated_at=now();
   perform public.grant_limited_event_rewards(v_sub.event_id,v_sub.student_id);
  end if;
 end if;return true;end; $$;

revoke all on function public.grant_limited_event_rewards(uuid,uuid) from public;
revoke all on function public.record_limited_event_progress(uuid,text,text,bigint) from public;
revoke all on function public.track_limited_event_quiz() from public;
revoke all on function public.track_limited_event_exam() from public;
revoke all on function public.track_limited_event_flashcards() from public;
revoke all on function public.track_limited_event_mastery() from public;
revoke all on function public.track_limited_event_xp() from public;
revoke all on function public.track_limited_event_daily_activity() from public;
revoke all on function public.submit_limited_event_work(uuid,uuid,text,text) from public;
revoke all on function public.review_limited_event_submission(uuid,boolean,text) from public;
grant execute on function public.submit_limited_event_work(uuid,uuid,text,text) to authenticated;
grant execute on function public.review_limited_event_submission(uuid,boolean,text) to authenticated;
