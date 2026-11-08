-- Achievement reward rebalance and topic-attribution repair.
-- Easy 50-100, Medium 125-250, Hard 300-500, Legendary 600-1,000 XP.
-- Previously unlocked achievements receive only the unpaid difference.

alter table public.achievement_definitions
  drop constraint if exists achievement_definitions_xp_reward_check;
alter table public.achievement_definitions
  add constraint achievement_definitions_xp_reward_check
  check (xp_reward >= 0 and xp_reward <= 1000);

select set_config('app.skip_achievement_catalogue_refresh','on',true);

with ranked as (
  select d.slug,d.difficulty,d.condition_type,d.threshold,
    percent_rank() over (
      partition by d.condition_type,d.difficulty
      order by d.threshold,d.slug
    ) as difficulty_position
  from public.achievement_definitions d
  where d.condition_type <> 'legacy_mastered_topics'
),
rewards as (
  select slug,
    case difficulty
      when 'easy' then 50 + round(difficulty_position*50)::integer
      when 'medium' then 125 + round(difficulty_position*125)::integer
      when 'hard' then 300 + round(difficulty_position*200)::integer
      when 'legendary' then 600 + round(difficulty_position*400)::integer
      else 50
    end as new_reward
  from ranked
)
update public.achievement_definitions d
set xp_reward=r.new_reward
from rewards r
where d.slug=r.slug
  and d.xp_reward is distinct from r.new_reward;

do $$
declare
  r record;
  v_paid integer;
  v_delta integer;
  s record;
  fn record;
  v_definition text;
  v_old text := $old$v_topic := nullif(trim(coalesce(v_question.topic, v_quiz.topic, '')), '');$old$;
  v_new text := $new$v_topic := nullif(trim(coalesce(
    v_question.topic,
    v_quiz.topic,
    (select nullif(trim(sm.source_title),'')
       from public.quiz_source_metadata sm
      where sm.quiz_id=v_quiz.id
      limit 1),
    v_quiz.title,
    ''
  )), '');$new$;
begin
  for r in
    select sa.student_id,sa.achievement_slug,d.name,d.xp_reward
    from public.student_achievements sa
    join public.achievement_definitions d on d.slug=sa.achievement_slug
    join public.profiles p on p.id=sa.student_id
    where sa.unlocked_at is not null
      and p.role::text='student'
      and p.grade in (9,11)
      and d.condition_type <> 'legacy_mastered_topics'
  loop
    select coalesce(sum(l.xp_awarded),0)::integer into v_paid
    from public.student_xp_ledger l
    where l.student_id=r.student_id
      and l.source_type='achievement'
      and l.details->>'achievement_slug'=r.achievement_slug;

    v_delta:=greatest(r.xp_reward-v_paid,0);
    if v_delta>0 then
      perform public._apply_student_xp(
        r.student_id,'achievement',
        r.achievement_slug||':reward_rebalance:20261106',
        v_delta,
        jsonb_build_object(
          'achievement_slug',r.achievement_slug,
          'achievement_name',r.name,
          'reward_rebalance',true,
          'previously_awarded_xp',v_paid,
          'new_total_achievement_reward',r.xp_reward
        )
      );
    end if;
  end loop;

  -- Preserve a meaningful topic for new practice events. Older events with
  -- only a generic "General" topic cannot safely be attributed retroactively.
  for fn in
    select p.oid
    from pg_proc p
    join pg_namespace n on n.oid=p.pronamespace
    where n.nspname='public'
      and p.prosrc like '%student_topic_mastery%'
      and p.prosrc like '%v_topic := nullif(trim(coalesce(v_question.topic, v_quiz.topic%'
  loop
    v_definition:=pg_get_functiondef(fn.oid);
    if position(v_old in v_definition)>0 then
      execute replace(v_definition,v_old,v_new);
    end if;
  end loop;

  for s in
    select id from public.profiles
    where role::text='student' and grade in (9,11)
  loop
    perform public.refresh_student_rewards(s.id);
    perform public.refresh_student_xp_achievements(s.id);
  end loop;
end $$;
