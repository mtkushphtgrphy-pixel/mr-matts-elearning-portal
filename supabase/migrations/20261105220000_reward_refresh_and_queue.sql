-- Stage 2: reward calculation, queue-based resource updates, and portal RPCs.
-- Safe to run after 20261105210000_resource_topics_and_achievement_expansion.sql.
begin;

create table if not exists public.student_reward_refresh_queue (
  student_id uuid primary key references public.profiles(id) on delete cascade,
  requested_at timestamptz not null default now()
);

create index if not exists student_reward_refresh_queue_requested_at_idx
  on public.student_reward_refresh_queue(requested_at);

-- 4. Recalculate student progress from server-recorded activity.
-- A PPTX topic is mastered only after >=5 distinct questions and >=80% accuracy.
-- The quiz-source title fallback connects questions generated from the
-- presentation to the uploaded resource even when question topic labels differ.
create or replace function public.refresh_student_rewards(p_student_id uuid)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $function$
declare
  v_grade smallint;
  v_revision_questions integer := 0;
  v_quiz_completions integer := 0;
  v_correct_answers integer := 0;
  v_revision_activities integer := 0;
  v_mastered_pptx_topics integer := 0;
  v_exams integer := 0;
  v_perfect integer := 0;
  v_biology_questions integer := 0;
  v_chemistry_questions integer := 0;
  v_biology_correct integer := 0;
  v_chemistry_correct integer := 0;
  v_learning_days integer := 0;
  v_streak_days integer := 0;
  v_characters integer := 0;
  v_flashcards integer := 0;
  v_mistakes_resolved integer := 0;
  v_xp bigint := 0;
  v_metric record;
begin
  if p_student_id is null then return; end if;

  select grade::smallint into v_grade
  from public.profiles
  where id=p_student_id and role::text='student' and grade in (9,11);
  if v_grade is null then return; end if;

  select
    count(*)::integer,
    count(*) filter (where is_correct)::integer,
    count(distinct attempt_id)::integer,
    count(*) filter (where lower(subject) like '%biology%')::integer,
    count(*) filter (where lower(subject) like '%chemistry%')::integer,
    count(*) filter (where is_correct and lower(subject) like '%biology%')::integer,
    count(*) filter (where is_correct and lower(subject) like '%chemistry%')::integer
  into
    v_revision_questions,v_correct_answers,v_revision_activities,
    v_biology_questions,v_chemistry_questions,
    v_biology_correct,v_chemistry_correct
  from public.student_question_result_events
  where student_id=p_student_id;

  select count(distinct quiz_id)::integer into v_quiz_completions
  from public.quiz_attempts
  where user_id=p_student_id and completed is true;

  select count(distinct r.id)::integer into v_mastered_pptx_topics
  from public.resources r
  join public.student_topic_mastery tm
    on tm.student_id=p_student_id
   and tm.grade=v_grade
   and tm.questions_attempted >= 5
   and tm.mastery_percent >= 80
   and (
     regexp_replace(lower(trim(coalesce(tm.topic,''))),'[^a-z0-9]+','','g')
       = regexp_replace(lower(trim(coalesce(r.title,''))),'[^a-z0-9]+','','g')
     or exists (
       select 1
       from public.student_question_result_events e
       join public.quiz_source_metadata sm on sm.quiz_id=e.quiz_id
       where e.student_id=p_student_id
         and e.grade=v_grade
         and coalesce(e.topic,'')=tm.topic
         and regexp_replace(
               lower(trim(regexp_replace(coalesce(sm.source_title,''),'[.]pptx$','','i'))),
               '[^a-z0-9]+','','g'
             ) in (
               regexp_replace(lower(trim(coalesce(r.title,''))),'[^a-z0-9]+','','g'),
               regexp_replace(
                 lower(trim(regexp_replace(coalesce(r.file_name,''),'[.]pptx$','','i'))),
                 '[^a-z0-9]+','','g'
               )
             )
     )
   )
  where r.grade=v_grade
    and r.published is true
    and (
      right(lower(coalesce(r.file_name,'')),5) = '.pptx'
      or right(lower(coalesce(r.file_path,'')),5) = '.pptx'
      or lower(coalesce(r.mime_type,'')) = 'application/vnd.openxmlformats-officedocument.presentationml.presentation'
    );

  select count(*)::integer,
         count(*) filter (where max_score>0 and score=max_score)::integer
    into v_exams,v_perfect
  from public.exam_attempts
  where student_id=p_student_id and status='graded';

  select count(*)::integer into v_characters
  from public.student_unlocked_characters where student_id=p_student_id;

  select count(*)::integer into v_flashcards
  from public.student_flashcard_xp_events where student_id=p_student_id;

  select count(*)::integer into v_mistakes_resolved
  from public.student_mistakes
  where student_id=p_student_id and understood_at is not null;

  select coalesce(total_xp,0) into v_xp
  from public.student_xp_accounts where student_id=p_student_id;
  v_xp:=coalesce(v_xp,0);

  with activity_dates as (
    select distinct created_at::date as activity_day
    from public.student_question_result_events where student_id=p_student_id
    union
    select distinct started_at::date
    from public.exam_attempts where student_id=p_student_id
  ),
  numbered as (
    select activity_day,
      activity_day-(row_number() over(order by activity_day))::integer as streak_group
    from activity_dates
  ),
  streak_groups as (
    select streak_group,count(*)::integer as days_in_streak
    from numbered group by streak_group
  )
  select
    (select count(*)::integer from activity_dates),
    coalesce((select max(days_in_streak) from streak_groups),0)::integer
  into v_learning_days,v_streak_days;

  for v_metric in
    select d.slug,d.threshold,d.condition_type,
      case d.condition_type
        when 'revision_questions' then v_revision_questions
        when 'quiz_questions' then v_revision_questions
        when 'quiz_completions' then v_quiz_completions
        when 'correct_answers' then v_correct_answers
        when 'quiz_correct' then v_correct_answers
        when 'revision_activities' then v_revision_activities
        when 'mastered_topics' then 0
        when 'legacy_mastered_topics' then 0
        when 'pptx_topics_mastered' then v_mastered_pptx_topics
        when 'exam_simulations' then v_exams
        when 'perfect_exams' then v_perfect
        when 'biology_questions' then v_biology_questions
        when 'chemistry_questions' then v_chemistry_questions
        when 'biology_correct' then v_biology_correct
        when 'chemistry_correct' then v_chemistry_correct
        when 'learning_days' then v_learning_days
        when 'streak_days' then v_streak_days
        when 'characters_collected' then v_characters
        when 'flashcards_reviewed' then v_flashcards
        when 'mistakes_resolved' then v_mistakes_resolved
        when 'xp_total' then least(v_xp,2147483647)::integer
        else 0
      end as current_progress
    from public.achievement_definitions d
    where (d.grade_scope='shared' or d.grade_scope=v_grade::text)
      and d.condition_type <> 'legacy_mastered_topics'
  loop
    insert into public.student_achievements
      (student_id,achievement_slug,progress,unlocked_at,updated_at)
    values (
      p_student_id,v_metric.slug,
      least(v_metric.current_progress,v_metric.threshold),
      case when v_metric.current_progress>=v_metric.threshold then now() else null end,
      now()
    )
    on conflict (student_id,achievement_slug) do update
      set progress=greatest(public.student_achievements.progress,excluded.progress),
          unlocked_at=coalesce(public.student_achievements.unlocked_at,excluded.unlocked_at),
          updated_at=now();
  end loop;

  insert into public.student_unlocked_characters
    (student_id,character_slug,source_achievement_slug)
  select p_student_id,c.slug,c.unlock_achievement_slug
  from public.avatar_characters c
  join public.student_achievements a
    on a.student_id=p_student_id
   and a.achievement_slug=c.unlock_achievement_slug
   and a.unlocked_at is not null
  where c.is_active=true and c.unlock_achievement_slug is not null
  on conflict (student_id,character_slug) do nothing;

  insert into public.student_unlocked_skins
    (student_id,skin_slug,source_achievement_slug)
  select distinct p_student_id,s.slug,a.achievement_slug
  from public.avatar_skins s
  join public.student_unlocked_characters uc
    on uc.student_id=p_student_id and uc.character_slug=s.character_slug
  join public.student_achievements a
    on a.student_id=p_student_id and a.unlocked_at is not null
  join public.achievement_definitions d on d.slug=a.achievement_slug
  where s.is_active=true and s.tier<>'base'
    and d.reward_skin_tier=s.tier
  on conflict (student_id,skin_slug) do nothing;
end;
$function$;

revoke all on function public.refresh_student_rewards(uuid) from public,anon,authenticated;

-- Achievement XP is server-authoritative and individually configured.
create or replace function public.award_achievement_xp()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $function$
declare
  v_xp integer;
  v_name text;
begin
  if new.unlocked_at is null or old.unlocked_at is not null then return new; end if;

  select coalesce(d.xp_reward,5),d.name
    into v_xp,v_name
  from public.achievement_definitions d
  where d.slug=new.achievement_slug;

  if coalesce(v_xp,0)>0 then
    perform public._apply_student_xp(
      new.student_id,'achievement',new.achievement_slug,v_xp,
      jsonb_build_object('achievement_slug',new.achievement_slug,'achievement_name',v_name)
    );
  end if;
  return new;
end;
$function$;


-- Resource edits update the topic catalogue immediately and queue students
-- for a bounded reward refresh. Never recalculate an entire grade inside the
-- teacher's resource INSERT/UPDATE/DELETE transaction.
create or replace function public.handle_pptx_resource_change()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $function$
begin
  if tg_op='DELETE' then
    perform public.sync_pptx_topic_achievement_definitions(old.grade::smallint);
    insert into public.student_reward_refresh_queue(student_id, requested_at)
    select id, now()
    from public.profiles
    where role::text='student' and grade=old.grade
    on conflict (student_id) do update set requested_at=excluded.requested_at;
    return old;
  end if;

  if tg_op='UPDATE' and old.grade is distinct from new.grade then
    perform public.sync_pptx_topic_achievement_definitions(old.grade::smallint);
    insert into public.student_reward_refresh_queue(student_id, requested_at)
    select id, now()
    from public.profiles
    where role::text='student' and grade=old.grade
    on conflict (student_id) do update set requested_at=excluded.requested_at;
  end if;

  perform public.sync_pptx_topic_achievement_definitions(new.grade::smallint);
  insert into public.student_reward_refresh_queue(student_id, requested_at)
  select id, now()
  from public.profiles
  where role::text='student' and grade=new.grade
  on conflict (student_id) do update set requested_at=excluded.requested_at;

  return new;
end;
$function$;

revoke all on function public.handle_pptx_resource_change() from public,anon,authenticated;

drop trigger if exists trg_sync_pptx_topic_achievements on public.resources;
create trigger trg_sync_pptx_topic_achievements
after insert or update of grade,title,file_name,file_path,mime_type,published or delete
on public.resources
for each row execute function public.handle_pptx_resource_change();

-- XP milestones refresh only XP definitions, avoiding a full catalogue scan.
create or replace function public.refresh_student_xp_achievements(p_student_id uuid)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $function$
declare
  v_grade smallint;
  v_xp bigint := 0;
  v_metric record;
begin
  select grade::smallint into v_grade
  from public.profiles
  where id=p_student_id and role::text='student' and grade in (9,11);
  if v_grade is null then return; end if;

  select coalesce(total_xp,0) into v_xp
  from public.student_xp_accounts where student_id=p_student_id;
  v_xp:=coalesce(v_xp,0);

  for v_metric in
    select slug,threshold from public.achievement_definitions
    where condition_type='xp_total'
      and (grade_scope='shared' or grade_scope=v_grade::text)
  loop
    insert into public.student_achievements
      (student_id,achievement_slug,progress,unlocked_at,updated_at)
    values (
      p_student_id,v_metric.slug,
      least(v_xp,v_metric.threshold)::integer,
      case when v_xp>=v_metric.threshold then now() else null end,
      now()
    )
    on conflict (student_id,achievement_slug) do update
      set progress=greatest(public.student_achievements.progress,excluded.progress),
          unlocked_at=coalesce(public.student_achievements.unlocked_at,excluded.unlocked_at),
          updated_at=now();
  end loop;
end;
$function$;

revoke all on function public.refresh_student_xp_achievements(uuid) from public,anon,authenticated;

create or replace function public.trigger_refresh_rewards_after_xp()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $function$
begin
  if pg_trigger_depth()>1 then return new; end if;
  perform public.refresh_student_xp_achievements(new.student_id);
  return new;
end;
$function$;

revoke all on function public.trigger_refresh_rewards_after_xp() from public,anon,authenticated;
drop trigger if exists trg_refresh_rewards_after_xp on public.student_xp_accounts;
create trigger trg_refresh_rewards_after_xp
after insert or update of total_xp on public.student_xp_accounts
for each row execute function public.trigger_refresh_rewards_after_xp();

-- RkBot completion is grade-aware: students complete every achievement
-- visible in their own grade portal plus shared milestones.
create or replace function public.get_my_achievement_completion()
returns table (
  unlocked_count bigint,
  total_count bigint
)
language sql
security definer
set search_path = public, auth
as $function$
  select
    count(*) filter (where sa.unlocked_at is not null)::bigint,
    count(*)::bigint
  from public.achievement_definitions d
  join public.profiles p
    on p.id=auth.uid()
   and p.role::text='student'
   and p.grade in (9,11)
  left join public.student_achievements sa
    on sa.achievement_slug=d.slug
   and sa.student_id=auth.uid()
  where (d.grade_scope='shared' or d.grade_scope=p.grade::text)
    and d.condition_type <> 'legacy_mastered_topics';
$function$;

revoke all on function public.get_my_achievement_completion() from public;
grant execute on function public.get_my_achievement_completion() to authenticated;

-- Keep classmate-card achievement totals aligned with the active grade catalogue.
create or replace function public.get_grade_classmate_profiles()
returns table (
  is_self boolean,
  display_name text,
  grade integer,
  total_xp bigint,
  selected_character_slug text,
  selected_variant_slug text,
  achievement_count bigint
)
language plpgsql
security definer
set search_path = public, auth
as $function$
declare
  v_grade integer;
begin
  select p.grade::integer into v_grade
  from public.profiles p
  where p.id=auth.uid() and p.role::text='student';

  if v_grade not in (9,11) then
    raise exception 'Student profile or grade is not valid';
  end if;

  return query
  select
    (p.id=auth.uid()),
    coalesce(nullif(trim(p.display_name),''),nullif(trim(p.username),''),'Student')::text,
    p.grade::integer,
    coalesce(x.total_xp,0)::bigint,
    coalesce(a.selected_character_slug,'explorer')::text,
    a.selected_variant_slug::text,
    coalesce(ac.achievement_count,0)::bigint
  from public.profiles p
  left join lateral (
    select sum(l.xp_awarded)::bigint as total_xp
    from public.student_xp_ledger l
    where l.student_id=p.id
  ) x on true
  left join public.student_avatar_profiles a on a.student_id=p.id
  left join lateral (
    select count(*)::bigint as achievement_count
    from public.achievement_definitions d
    join public.student_achievements sa
      on sa.achievement_slug=d.slug
     and sa.student_id=p.id
     and sa.unlocked_at is not null
    where d.condition_type <> 'legacy_mastered_topics'
      and (d.grade_scope='shared' or d.grade_scope=p.grade::text)
  ) ac on true
  where p.role::text='student' and p.grade::integer=v_grade
  order by coalesce(x.total_xp,0) desc,p.display_name asc;
end;
$function$;

revoke all on function public.get_grade_classmate_profiles() from public;
grant execute on function public.get_grade_classmate_profiles() to authenticated;


commit;
