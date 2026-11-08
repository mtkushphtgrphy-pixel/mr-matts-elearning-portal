-- Achievement reward rebalance, one-time progress reset, and collection lootboxes.
-- Preserves existing XP balances, lifetime XP, avatar ownership, and purchased/unopened chests.
-- Achievement progress restarts from zero against a per-student baseline of historical activity.
begin;

-- Keep this migration safe to re-run without granting collection chests during baseline capture.
drop trigger if exists trg_award_achievement_collection_lootboxes on public.student_achievements;

-- 1. Store each student's historical progress as a baseline. This lets the portal
-- count only new activity after this migration without deleting quiz/exam/revision records.
create table if not exists public.student_achievement_reset_baselines (
  student_id uuid not null references public.profiles(id) on delete cascade,
  achievement_slug text not null references public.achievement_definitions(slug) on delete cascade,
  baseline_progress integer not null default 0 check (baseline_progress >= 0),
  reset_at timestamptz not null default now(),
  primary key (student_id, achievement_slug)
);
alter table public.student_achievement_reset_baselines enable row level security;
drop policy if exists student_read_own_achievement_reset_baselines on public.student_achievement_reset_baselines;
create policy student_read_own_achievement_reset_baselines
  on public.student_achievement_reset_baselines
  for select to authenticated using (student_id=auth.uid());
revoke all on public.student_achievement_reset_baselines from anon,authenticated;
grant select on public.student_achievement_reset_baselines to authenticated;

-- Refresh each student's current server-calculated metrics once, without awarding
-- any additional XP, so the baseline captures existing activity accurately.
alter table public.student_achievements disable trigger trg_award_achievement_xp;
do $baseline$
declare r record;
begin
  for r in
    select id from public.profiles
    where role::text='student' and grade in (9,11)
    order by id
  loop
    perform public.refresh_student_rewards(r.id);
    perform public.refresh_student_xp_achievements(r.id);
  end loop;
end;
$baseline$;

-- A baseline is written only once. Re-running this migration will not move it forward.
insert into public.student_achievement_reset_baselines
  (student_id,achievement_slug,baseline_progress)
select student_id,achievement_slug,greatest(progress,0)
from public.student_achievements
on conflict (student_id,achievement_slug) do nothing;

-- Streaks, active learning days, and PPTX topic mastery are recalculated from
-- post-reset timestamps rather than subtracting a historical maximum/count.
update public.student_achievement_reset_baselines b
set baseline_progress=0
from public.achievement_definitions d
where d.slug=b.achievement_slug
  and d.condition_type in ('pptx_topics_mastered','learning_days','streak_days');

-- Reset every student's achievement unlocks and progress. Other learning data is untouched.
delete from public.student_achievements;
alter table public.student_achievements enable trigger trg_award_achievement_xp;

-- 2. Raise the reward ceiling and allocate rewards across difficulty bands.
alter table public.achievement_definitions
  drop constraint if exists achievement_definitions_xp_reward_check;

with ranked as (
  select
    slug,
    case difficulty
      when 'easy' then 50
      when 'medium' then 125
      when 'hard' then 300
      when 'legendary' then 600
      else 50
    end as low_reward,
    case difficulty
      when 'easy' then 100
      when 'medium' then 250
      when 'hard' then 500
      when 'legendary' then 1000
      else 50
    end as high_reward,
    row_number() over (
      partition by category,grade_scope,difficulty
      order by threshold,slug
    ) as reward_rank,
    count(*) over (
      partition by category,grade_scope,difficulty
    ) as reward_count
  from public.achievement_definitions
)
update public.achievement_definitions d
set xp_reward=round(
  r.low_reward +
  (r.high_reward-r.low_reward) *
  ((r.reward_rank-1)::numeric / greatest(r.reward_count-1,1))
)::integer
from ranked r
where r.slug=d.slug;

alter table public.achievement_definitions
  add constraint achievement_definitions_xp_reward_check
  check (xp_reward between 50 and 1000);

-- 3. Make the normal reward refresh subtract the historical baseline BEFORE
-- applying the achievement threshold, so every achievement can be earned anew.
create or replace function public.refresh_student_rewards(p_student_id uuid)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $function$
declare
  v_grade smallint;
  v_reset_at timestamptz;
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

  select min(reset_at) into v_reset_at
  from public.student_achievement_reset_baselines
  where student_id=p_student_id;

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
   and (v_reset_at is null or tm.last_practised_at >= v_reset_at)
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
    from public.student_question_result_events
    where student_id=p_student_id and (v_reset_at is null or created_at>=v_reset_at)
    union
    select distinct started_at::date
    from public.exam_attempts
    where student_id=p_student_id and (v_reset_at is null or started_at>=v_reset_at)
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
      end as current_progress,
      coalesce(b.baseline_progress,0)::integer as baseline_progress
    from public.achievement_definitions d
    left join public.student_achievement_reset_baselines b
      on b.student_id=p_student_id and b.achievement_slug=d.slug
    where (d.grade_scope='shared' or d.grade_scope=v_grade::text)
      and d.condition_type <> 'legacy_mastered_topics'
  loop
    insert into public.student_achievements
      (student_id,achievement_slug,progress,unlocked_at,updated_at)
    values (
      p_student_id,v_metric.slug,
      least(greatest(v_metric.current_progress-v_metric.baseline_progress,0),v_metric.threshold),
      case when greatest(v_metric.current_progress-v_metric.baseline_progress,0)>=v_metric.threshold then now() else null end,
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
    select d.slug,d.threshold,coalesce(b.baseline_progress,0)::integer as baseline_progress
    from public.achievement_definitions d
    left join public.student_achievement_reset_baselines b
      on b.student_id=p_student_id and b.achievement_slug=d.slug
    where d.condition_type='xp_total'
      and (d.grade_scope='shared' or d.grade_scope=v_grade::text)
  loop
    insert into public.student_achievements
      (student_id,achievement_slug,progress,unlocked_at,updated_at)
    values (
      p_student_id,v_metric.slug,
      least(greatest(v_xp-v_metric.baseline_progress,0),v_metric.threshold)::integer,
      case when greatest(v_xp-v_metric.baseline_progress,0)>=v_metric.threshold then now() else null end,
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

-- Achievement XP is awarded once per reset generation. The original ledger rows
-- remain intact, while a newly earned post-reset achievement gets its new reward.
create or replace function public.award_achievement_xp()
returns trigger
language plpgsql
security definer
set search_path=public,pg_temp
as $function$
declare
  v_xp integer;
  v_name text;
  v_reset_at timestamptz;
  v_source_key text;
begin
  if new.unlocked_at is null or old.unlocked_at is not null then return new; end if;

  select coalesce(d.xp_reward,50),d.name
    into v_xp,v_name
  from public.achievement_definitions d
  where d.slug=new.achievement_slug;

  select reset_at into v_reset_at
  from public.student_achievement_reset_baselines
  where student_id=new.student_id and achievement_slug=new.achievement_slug;

  v_source_key:=new.achievement_slug||':'||
    to_char(coalesce(v_reset_at,now()),'YYYYMMDDHH24MISSUS');

  if coalesce(v_xp,0)>0 then
    perform public._apply_student_xp(
      new.student_id,'achievement',v_source_key,v_xp,
      jsonb_build_object(
        'achievement_slug',new.achievement_slug,
        'achievement_name',v_name,
        'achievement_reset_at',v_reset_at
      )
    );
  end if;
  return new;
end;
$function$;
revoke all on function public.award_achievement_xp() from public,anon,authenticated;

-- 4. Award one-time collection chests at total unlocked-achievement milestones.
-- Only Basic and Gold chests are used; Gold is the maximum achievement reward.
create table if not exists public.student_achievement_collection_rewards (
  id uuid primary key default gen_random_uuid(),
  student_id uuid not null references public.profiles(id) on delete cascade,
  milestone_count integer not null check (milestone_count in (10,25,50,100,200,500,1000)),
  chest_slug text not null references public.avatar_lootbox_catalog(chest_slug),
  awarded_at timestamptz not null default now(),
  unique(student_id,milestone_count)
);
alter table public.student_achievement_collection_rewards enable row level security;
drop policy if exists student_read_own_achievement_collection_rewards on public.student_achievement_collection_rewards;
create policy student_read_own_achievement_collection_rewards
  on public.student_achievement_collection_rewards
  for select to authenticated using (student_id=auth.uid());
revoke all on public.student_achievement_collection_rewards from anon,authenticated;
grant select on public.student_achievement_collection_rewards to authenticated;

create or replace function public.award_achievement_collection_lootboxes()
returns trigger
language plpgsql
security definer
set search_path=public,pg_temp
as $function$
declare
  v_grade integer;
  v_unlocked_count integer:=0;
  v_reward record;
  v_reward_id uuid;
begin
  if tg_op='UPDATE' then
    if old.unlocked_at is not null or new.unlocked_at is null then return new; end if;
  elsif new.unlocked_at is null then
    return new;
  end if;

  select grade::integer into v_grade
  from public.profiles
  where id=new.student_id and role::text='student';
  if v_grade is null or v_grade not in (9,11) then return new; end if;

  select count(*)::integer into v_unlocked_count
  from public.student_achievements sa
  join public.achievement_definitions d on d.slug=sa.achievement_slug
  where sa.student_id=new.student_id
    and sa.unlocked_at is not null
    and d.condition_type<>'legacy_mastered_topics'
    and (d.grade_scope='shared' or d.grade_scope=v_grade::text);

  for v_reward in
    select * from (values
      (10,'basic'::text),
      (25,'basic'::text),
      (50,'gold'::text),
      (100,'gold'::text),
      (200,'gold'::text),
      (500,'gold'::text),
      (1000,'gold'::text)
    ) as milestones(milestone_count,chest_slug)
    where v_unlocked_count>=milestone_count
  loop
    v_reward_id:=null;
    insert into public.student_achievement_collection_rewards
      (student_id,milestone_count,chest_slug)
    values (new.student_id,v_reward.milestone_count,v_reward.chest_slug)
    on conflict (student_id,milestone_count) do nothing
    returning id into v_reward_id;

    if v_reward_id is not null then
      insert into public.student_lootbox_inventory
        (student_id,chest_slug,quantity,updated_at)
      values (new.student_id,v_reward.chest_slug,1,now())
      on conflict (student_id,chest_slug) do update
        set quantity=public.student_lootbox_inventory.quantity+1,
            updated_at=now();
    end if;
  end loop;

  return new;
end;
$function$;
revoke all on function public.award_achievement_collection_lootboxes() from public,anon,authenticated;

drop trigger if exists trg_award_achievement_collection_lootboxes on public.student_achievements;
create trigger trg_award_achievement_collection_lootboxes
after insert or update of unlocked_at on public.student_achievements
for each row execute function public.award_achievement_collection_lootboxes();

commit;
