-- Resource-aligned topics and a larger, category-based achievement catalogue.
-- Each published teacher-uploaded .pptx is one topic in its own grade.
-- Achievement XP is deliberately modest so the existing XP rank ladder remains meaningful.

begin;

-- ---------------------------------------------------------------------
-- 1. Expand achievement categories and add an explicit XP reward per award.
-- ---------------------------------------------------------------------
alter table public.achievement_definitions
  drop constraint if exists achievement_definitions_category_check;

alter table public.achievement_definitions
  add constraint achievement_definitions_category_check
  check (category in (
    'revision','mastery','exam','consistency','collection',
    'quizzes','characters','streaks','xp','flashcards','recovery'
  ));

alter table public.achievement_definitions
  add column if not exists xp_reward integer not null default 5
  check (xp_reward between 0 and 100);

-- Replace the former 30/100/300/3000 XP scale with controlled rewards.
update public.achievement_definitions
set xp_reward = case difficulty
  when 'easy' then 5
  when 'medium' then 10
  when 'hard' then 15
  when 'legendary' then 25
  else 5
end;

-- The old generic topic metric did not distinguish teacher-uploaded topics.
-- Retain its historical rows/progress, but stop using it for new progress.
update public.achievement_definitions
set name = 'Legacy Topic Milestone ' || threshold,
    condition_type = 'legacy_mastered_topics',
    category = 'collection',
    description = 'Legacy topic milestone retained for historical progress. Current topic mastery is counted from published teacher PowerPoint topics.'
where condition_type = 'mastered_topics';

-- ---------------------------------------------------------------------
-- 2. Seed 715 additional milestones across the improved learning features.
-- The catalogue is data-driven: adding definitions never requires frontend
-- hardcoding, and all XP amounts are stored with the achievement itself.
-- ---------------------------------------------------------------------
with families(metric, category, title, verb, unit, multiplier) as (
  values
    ('quiz_questions','quizzes','Quiz Questions Answered','Answer','quiz questions',10),
    ('quiz_completions','quizzes','Unique Quizzes Completed','Complete','different quizzes',1),
    ('quiz_correct','quizzes','Correct Quiz Answers','Get','quiz answers correct',10),
    ('revision_activities','revision','Revision Sessions','Complete','revision sessions',1),
    ('exam_simulations','exam','Exam Simulations','Complete','exam simulations',1),
    ('perfect_exams','exam','Perfect Exam Papers','Earn full marks in','exam simulations',1),
    ('streak_days','streaks','Learning Streaks','Build a streak of','consecutive learning days',1),
    ('xp_total','xp','Lifetime XP Milestones','Earn','total XP',4000),
    ('characters_collected','characters','Avatar Collection','Collect','different characters',1),
    ('flashcards_reviewed','flashcards','Flashcards Reviewed','Review','different flashcards',1),
    ('mistakes_resolved','recovery','Mistakes Mastered','Mark','mistakes as understood',1)
),
milestones as (
  select f.*, n, n * multiplier as target
  from families f
  cross join generate_series(1,65) n
)
insert into public.achievement_definitions
  (slug,name,description,category,difficulty,condition_type,threshold,
   reward_skin_tier,grade_scope,xp_reward)
select
  'next_' || metric || '_' || lpad(n::text,3,'0'),
  title || ' ' || target,
  verb || ' ' || target || ' ' || unit || '.',
  category,
  case when n <= 10 then 'easy'
       when n <= 25 then 'medium'
       when n <= 45 then 'hard'
       else 'legendary' end,
  metric,
  target,
  null,
  'shared',
  case when n <= 10 then 5
       when n <= 25 then 10
       when n <= 45 then 15
       else 25 end
from milestones
on conflict (slug) do update set
  name=excluded.name,
  description=excluded.description,
  category=excluded.category,
  difficulty=excluded.difficulty,
  condition_type=excluded.condition_type,
  threshold=excluded.threshold,
  grade_scope=excluded.grade_scope,
  xp_reward=excluded.xp_reward;

-- Exact XP-rank milestone achievements use the portal's existing thresholds.
insert into public.achievement_definitions
  (slug,name,description,category,difficulty,condition_type,threshold,
   reward_skin_tier,grade_scope,xp_reward)
values
  ('xp_rank_bronze_7500','Bronze Rank','Reach Bronze rank at 7,500 lifetime XP.','xp','medium','xp_total',7500,null,'shared',10),
  ('xp_rank_silver_25000','Silver Rank','Reach Silver rank at 25,000 lifetime XP.','xp','hard','xp_total',25000,null,'shared',15),
  ('xp_rank_gold_50000','Gold Rank','Reach Gold rank at 50,000 lifetime XP.','xp','hard','xp_total',50000,null,'shared',15),
  ('xp_rank_platinum_80000','Platinum Rank','Reach Platinum rank at 80,000 lifetime XP.','xp','legendary','xp_total',80000,null,'shared',25),
  ('xp_rank_diamond_110000','Diamond Rank','Reach Diamond rank at 110,000 lifetime XP.','xp','legendary','xp_total',110000,null,'shared',25),
  ('xp_rank_elite_150000','Elite Rank','Reach Elite rank at 150,000 lifetime XP.','xp','legendary','xp_total',150000,null,'shared',25),
  ('xp_rank_mythical_240000','Mythical Rank','Reach Mythical rank at 240,000 lifetime XP.','xp','legendary','xp_total',240000,null,'shared',25)
on conflict (slug) do update set
  name=excluded.name,description=excluded.description,category=excluded.category,
  difficulty=excluded.difficulty,condition_type=excluded.condition_type,
  threshold=excluded.threshold,grade_scope=excluded.grade_scope,
  xp_reward=excluded.xp_reward;

-- ---------------------------------------------------------------------
-- 3. Create one mastery achievement per available published PPTX topic.
-- A topic is matched by the teacher-uploaded presentation title to the
-- server-maintained student_topic_mastery.topic value. Each resource row
-- counts separately, even if two uploaded presentations share a title.
-- ---------------------------------------------------------------------
create or replace function public.sync_pptx_topic_achievement_definitions(p_grade smallint)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_topic_count integer;
begin
  if p_grade not in (9,11) then return; end if;

  select count(*)::integer into v_topic_count
  from public.resources r
  where r.grade = p_grade
    and r.published is true
    and (
      right(lower(coalesce(r.file_name,'')),5) = '.pptx' or right(lower(coalesce(r.file_path,'')),5) = '.pptx'
      or lower(coalesce(r.mime_type,'')) = 'application/vnd.openxmlformats-officedocument.presentationml.presentation'
    );

  insert into public.achievement_definitions
    (slug,name,description,category,difficulty,condition_type,threshold,
     reward_skin_tier,grade_scope,xp_reward)
  select
    'pptx_topics_mastered_g' || p_grade || '_' || lpad(n::text,3,'0'),
    'Master ' || n || ' ' || case when n=1 then 'Topic' else 'Topics' end,
    'Reach at least 80% mastery in ' || n || ' different published Grade ' || p_grade || ' PowerPoint topics.',
    'mastery',
    case when n <= 3 then 'easy' when n <= 7 then 'medium' when n <= 15 then 'hard' else 'legendary' end,
    'pptx_topics_mastered',
    n,
    null,
    p_grade::text,
    case when n <= 3 then 10 when n <= 7 then 15 when n <= 15 then 20 else 25 end
  from generate_series(1,v_topic_count) n
  on conflict (slug) do update set
    name=excluded.name,
    description=excluded.description,
    category=excluded.category,
    difficulty=excluded.difficulty,
    condition_type=excluded.condition_type,
    threshold=excluded.threshold,
    grade_scope=excluded.grade_scope,
    xp_reward=excluded.xp_reward;
end;
$$;

revoke all on function public.sync_pptx_topic_achievement_definitions(smallint) from public,anon,authenticated;

-- ---------------------------------------------------------------------
-- 4. Recalculate progress from trusted database records.
-- Mastered-topic progress is specifically the count of published PPTX
-- resources whose matching topic has reached >=80% mastery.
-- ---------------------------------------------------------------------
create or replace function public.refresh_student_rewards(p_student_id uuid)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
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
               lower(trim(regexp_replace(coalesce(sm.source_title,''),'[.]pptx
    and r.published is true
    and (
      right(lower(coalesce(r.file_name,'')),5) = '.pptx' or right(lower(coalesce(r.file_path,'')),5) = '.pptx'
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
    where d.grade_scope='shared' or d.grade_scope=v_grade::text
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
$$;

revoke all on function public.refresh_student_rewards(uuid) from public,anon,authenticated;

-- XP is now read from each definition. No browser-supplied amount is trusted.
create or replace function public.award_achievement_xp()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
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
$$;

-- ---------------------------------------------------------------------
-- 5. Keep topic totals and progress current when a teacher publishes,
-- replaces, or moves a PowerPoint resource to another grade.
-- ---------------------------------------------------------------------
create or replace function public.handle_pptx_resource_change()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_grade smallint;
  v_row record;
begin
  if tg_op='DELETE' then
    v_grade:=old.grade::smallint;
    perform public.sync_pptx_topic_achievement_definitions(v_grade);
    for v_row in select id from public.profiles where role::text='student' and grade=v_grade
    loop perform public.refresh_student_rewards(v_row.id); end loop;
    return old;
  end if;

  if tg_op='UPDATE' and old.grade is distinct from new.grade then
    perform public.sync_pptx_topic_achievement_definitions(old.grade::smallint);
    for v_row in select id from public.profiles where role::text='student' and grade=old.grade
    loop perform public.refresh_student_rewards(v_row.id); end loop;
  end if;

  perform public.sync_pptx_topic_achievement_definitions(new.grade::smallint);
  for v_row in select id from public.profiles where role::text='student' and grade=new.grade
  loop perform public.refresh_student_rewards(v_row.id); end loop;
  return new;
end;
$$;

revoke all on function public.handle_pptx_resource_change() from public,anon,authenticated;

drop trigger if exists trg_sync_pptx_topic_achievements on public.resources;
create trigger trg_sync_pptx_topic_achievements
after insert or update of grade,title,file_name,file_path,mime_type,published or delete
on public.resources
for each row execute function public.handle_pptx_resource_change();

-- XP milestone achievements refresh whenever XP changes. This deliberately
-- touches only XP definitions rather than recalculating every other metric.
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
      least(v_xp, v_metric.threshold)::integer,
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

-- Guard nested updates: XP awarded for an XP milestone must not recursively
-- invoke another full XP refresh inside the same transaction.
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

-- RkBot completion is grade-aware: a student must complete every achievement
-- visible in their own grade portal plus shared milestones, not the other grade's
-- subject-specific achievements that they cannot access.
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
  where d.grade_scope='shared' or d.grade_scope=p.grade::text;
$function$;

revoke all on function public.get_my_achievement_completion() from public;
grant execute on function public.get_my_achievement_completion() to authenticated;

-- Seed Grade 9 and Grade 11 topic achievement ladders, then refresh all students.
select public.sync_pptx_topic_achievement_definitions(9::smallint);
select public.sync_pptx_topic_achievement_definitions(11::smallint);

do $$
declare r record;
begin
  for r in select id from public.profiles where role::text='student' and grade in (9,11)
  loop
    perform public.refresh_student_rewards(r.id);
  end loop;
end;
$$;

commit;

-- XP rank thresholds remain: Bronze 7,500; Silver 25,000; Gold 50,000;
-- Platinum 80,000; Diamond 110,000; Elite 150,000; Mythical 240,000.
-- This migration adds 715 general milestones, exact rank milestones, and
-- one topic mastery milestone for every published PPTX in each grade.
,'','i'))),
               '[^a-z0-9]+','','g'
             ) in (
               regexp_replace(lower(trim(coalesce(r.title,''))),'[^a-z0-9]+','','g'),
               regexp_replace(
                 lower(trim(regexp_replace(coalesce(r.file_name,''),'[.]pptx
    and r.published is true
    and (
      right(lower(coalesce(r.file_name,'')),5) = '.pptx' or right(lower(coalesce(r.file_path,'')),5) = '.pptx'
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
    where d.grade_scope='shared' or d.grade_scope=v_grade::text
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
$$;

revoke all on function public.refresh_student_rewards(uuid) from public,anon,authenticated;

-- XP is now read from each definition. No browser-supplied amount is trusted.
create or replace function public.award_achievement_xp()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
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
$$;

-- ---------------------------------------------------------------------
-- 5. Keep topic totals and progress current when a teacher publishes,
-- replaces, or moves a PowerPoint resource to another grade.
-- ---------------------------------------------------------------------
create or replace function public.handle_pptx_resource_change()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_grade smallint;
  v_row record;
begin
  if tg_op='DELETE' then
    v_grade:=old.grade::smallint;
    perform public.sync_pptx_topic_achievement_definitions(v_grade);
    for v_row in select id from public.profiles where role::text='student' and grade=v_grade
    loop perform public.refresh_student_rewards(v_row.id); end loop;
    return old;
  end if;

  if tg_op='UPDATE' and old.grade is distinct from new.grade then
    perform public.sync_pptx_topic_achievement_definitions(old.grade::smallint);
    for v_row in select id from public.profiles where role::text='student' and grade=old.grade
    loop perform public.refresh_student_rewards(v_row.id); end loop;
  end if;

  perform public.sync_pptx_topic_achievement_definitions(new.grade::smallint);
  for v_row in select id from public.profiles where role::text='student' and grade=new.grade
  loop perform public.refresh_student_rewards(v_row.id); end loop;
  return new;
end;
$$;

revoke all on function public.handle_pptx_resource_change() from public,anon,authenticated;

drop trigger if exists trg_sync_pptx_topic_achievements on public.resources;
create trigger trg_sync_pptx_topic_achievements
after insert or update of grade,title,file_name,file_path,mime_type,published or delete
on public.resources
for each row execute function public.handle_pptx_resource_change();

-- XP milestone achievements refresh whenever XP changes. This deliberately
-- touches only XP definitions rather than recalculating every other metric.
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
      least(v_xp, v_metric.threshold)::integer,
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

-- Guard nested updates: XP awarded for an XP milestone must not recursively
-- invoke another full XP refresh inside the same transaction.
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

-- RkBot completion is grade-aware: a student must complete every achievement
-- visible in their own grade portal plus shared milestones, not the other grade's
-- subject-specific achievements that they cannot access.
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
  where d.grade_scope='shared' or d.grade_scope=p.grade::text;
$function$;

revoke all on function public.get_my_achievement_completion() from public;
grant execute on function public.get_my_achievement_completion() to authenticated;

-- Seed Grade 9 and Grade 11 topic achievement ladders, then refresh all students.
select public.sync_pptx_topic_achievement_definitions(9::smallint);
select public.sync_pptx_topic_achievement_definitions(11::smallint);

do $$
declare r record;
begin
  for r in select id from public.profiles where role::text='student' and grade in (9,11)
  loop
    perform public.refresh_student_rewards(r.id);
  end loop;
end;
$$;

commit;

-- XP rank thresholds remain: Bronze 7,500; Silver 25,000; Gold 50,000;
-- Platinum 80,000; Diamond 110,000; Elite 150,000; Mythical 240,000.
-- This migration adds 715 general milestones, exact rank milestones, and
-- one topic mastery milestone for every published PPTX in each grade.
,'','i'))),
                 '[^a-z0-9]+','','g'
               )
             )
     )
   )
  where r.grade=v_grade
    and r.published is true
    and (
      right(lower(coalesce(r.file_name,'')),5) = '.pptx' or right(lower(coalesce(r.file_path,'')),5) = '.pptx'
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
    where d.grade_scope='shared' or d.grade_scope=v_grade::text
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
$$;

revoke all on function public.refresh_student_rewards(uuid) from public,anon,authenticated;

-- XP is now read from each definition. No browser-supplied amount is trusted.
create or replace function public.award_achievement_xp()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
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
$$;

-- ---------------------------------------------------------------------
-- 5. Keep topic totals and progress current when a teacher publishes,
-- replaces, or moves a PowerPoint resource to another grade.
-- ---------------------------------------------------------------------
create or replace function public.handle_pptx_resource_change()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_grade smallint;
  v_row record;
begin
  if tg_op='DELETE' then
    v_grade:=old.grade::smallint;
    perform public.sync_pptx_topic_achievement_definitions(v_grade);
    for v_row in select id from public.profiles where role::text='student' and grade=v_grade
    loop perform public.refresh_student_rewards(v_row.id); end loop;
    return old;
  end if;

  if tg_op='UPDATE' and old.grade is distinct from new.grade then
    perform public.sync_pptx_topic_achievement_definitions(old.grade::smallint);
    for v_row in select id from public.profiles where role::text='student' and grade=old.grade
    loop perform public.refresh_student_rewards(v_row.id); end loop;
  end if;

  perform public.sync_pptx_topic_achievement_definitions(new.grade::smallint);
  for v_row in select id from public.profiles where role::text='student' and grade=new.grade
  loop perform public.refresh_student_rewards(v_row.id); end loop;
  return new;
end;
$$;

revoke all on function public.handle_pptx_resource_change() from public,anon,authenticated;

drop trigger if exists trg_sync_pptx_topic_achievements on public.resources;
create trigger trg_sync_pptx_topic_achievements
after insert or update of grade,title,file_name,file_path,mime_type,published or delete
on public.resources
for each row execute function public.handle_pptx_resource_change();

-- XP milestone achievements refresh whenever XP changes. This deliberately
-- touches only XP definitions rather than recalculating every other metric.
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
      least(v_xp, v_metric.threshold)::integer,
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

-- Guard nested updates: XP awarded for an XP milestone must not recursively
-- invoke another full XP refresh inside the same transaction.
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

-- RkBot completion is grade-aware: a student must complete every achievement
-- visible in their own grade portal plus shared milestones, not the other grade's
-- subject-specific achievements that they cannot access.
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
  where d.grade_scope='shared' or d.grade_scope=p.grade::text;
$function$;

revoke all on function public.get_my_achievement_completion() from public;
grant execute on function public.get_my_achievement_completion() to authenticated;

-- Seed Grade 9 and Grade 11 topic achievement ladders, then refresh all students.
select public.sync_pptx_topic_achievement_definitions(9::smallint);
select public.sync_pptx_topic_achievement_definitions(11::smallint);

do $$
declare r record;
begin
  for r in select id from public.profiles where role::text='student' and grade in (9,11)
  loop
    perform public.refresh_student_rewards(r.id);
  end loop;
end;
$$;

commit;

-- XP rank thresholds remain: Bronze 7,500; Silver 25,000; Gold 50,000;
-- Platinum 80,000; Diamond 110,000; Elite 150,000; Mythical 240,000.
-- This migration adds 715 general milestones, exact rank milestones, and
-- one topic mastery milestone for every published PPTX in each grade.
