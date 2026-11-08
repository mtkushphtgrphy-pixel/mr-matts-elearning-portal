-- Mr. Matt's eLearning Portal 2.0
-- Phase 3G: XP ranks, rank-based outfit unlocks, and achievement mini avatars.
-- Requires Phase 2.1, Phase 2C, Phase 3D, Phase 3E and Phase 3F.
-- Safe to run more than once.

begin;

insert into public.achievement_definitions
  (slug,name,description,category,difficulty,condition_type,threshold,reward_skin_tier,grade_scope)
values
  ('xp_rank_silver_outfit','Silver Rank Outfit','Reach Silver rank (25,000 XP) to unlock Bronze outfits.','collection','easy','xp_total',25000,'bronze','shared'),
  ('xp_rank_platinum_outfit','Platinum Rank Outfit','Reach Platinum rank (80,000 XP) to unlock Silver outfits.','collection','easy','xp_total',80000,'silver','shared'),
  ('xp_rank_mythical_outfit','Mythical Rank Outfit','Reach Mythical rank (240,000 XP) to unlock Gold outfits.','collection','easy','xp_total',240000,'gold','shared')
on conflict (slug) do update set
  name=excluded.name, description=excluded.description, category=excluded.category,
  difficulty=excluded.difficulty, condition_type=excluded.condition_type,
  threshold=excluded.threshold, reward_skin_tier=excluded.reward_skin_tier,
  grade_scope=excluded.grade_scope;

-- Retire the previous revision-count outfit rewards. Outfit progression is now
-- governed exclusively by lifetime XP rank milestones.
update public.achievement_definitions
set reward_skin_tier=null
where slug in ('avatar_bronze_25','avatar_silver_100','avatar_gold_250','avatar_elite_500',
               'revision_bronze_3','revision_silver_7','revision_gold_15','revision_diamond_30');

insert into public.achievement_definitions
  (slug,name,description,category,difficulty,condition_type,threshold,reward_skin_tier,grade_scope)
values
  ('unlock_botanist','Green Thumb','Master 5 different topics to unlock The Botanist mini avatar.','collection','medium','mastered_topics',5,null,'shared'),
  ('unlock_astronaut','Perfect Orbit','Complete 3 perfect exam simulations to unlock The Astronaut mini avatar.','collection','hard','perfect_exams',3,null,'shared'),
  ('unlock_phoenix','Rising Phoenix','Build a 30-day learning streak to unlock The Phoenix mini avatar.','collection','legendary','streak_days',30,null,'shared')
on conflict (slug) do update set
  name=excluded.name, description=excluded.description, category=excluded.category,
  difficulty=excluded.difficulty, condition_type=excluded.condition_type,
  threshold=excluded.threshold, reward_skin_tier=null, grade_scope='shared';

insert into public.avatar_characters
  (slug,name,description,asset_path,display_order,is_default,unlock_achievement_slug,is_active)
values
  ('botanist','The Botanist','A nature-loving explorer who turns curiosity into discovery.','',5,false,'unlock_botanist',true),
  ('astronaut','The Astronaut','A bold spacefarer who reaches new heights through learning.','',6,false,'unlock_astronaut',true),
  ('phoenix','The Phoenix','A symbol of resilience, consistency and rising stronger.','',7,false,'unlock_phoenix',true)
on conflict (slug) do update set
  name=excluded.name, description=excluded.description, asset_path=excluded.asset_path,
  display_order=excluded.display_order, is_default=false,
  unlock_achievement_slug=excluded.unlock_achievement_slug, is_active=true;

-- Each mini avatar has a starter look plus the three XP-ranked outfit tiers.
insert into public.avatar_skins
  (slug,character_slug,name,tier,description,asset_path,unlock_achievement_slug,display_order,is_active)
select
  c.slug || '_' || t.tier,
  c.slug,
  t.name,
  t.tier,
  t.description,
  '',
  t.achievement_slug,
  t.display_order,
  true
from public.avatar_characters c
cross join (values
  ('base','Signature Look','The original mini-avatar look.',null::text,0),
  ('bronze','Bronze Outfit','Unlocked at 25,000 XP (Silver rank).','xp_rank_silver_outfit',1),
  ('silver','Silver Outfit','Unlocked at 80,000 XP (Platinum rank).','xp_rank_platinum_outfit',2),
  ('gold','Gold Outfit','Unlocked at 240,000 XP (Mythical rank).','xp_rank_mythical_outfit',3)
) as t(tier,name,description,achievement_slug,display_order)
where c.slug in ('botanist','astronaut','phoenix')
on conflict (slug) do update set
  name=excluded.name,tier=excluded.tier,description=excluded.description,
  asset_path=excluded.asset_path,unlock_achievement_slug=excluded.unlock_achievement_slug,
  display_order=excluded.display_order,is_active=true;

-- A newly unlocked character receives its starter skin immediately.
create or replace function public.grant_character_base_skin()
returns trigger
language plpgsql
security definer
set search_path = public
as $
begin
  insert into public.student_unlocked_skins(student_id,skin_slug,source_achievement_slug)
  select new.student_id,s.slug,new.source_achievement_slug
  from public.avatar_skins s
  where s.character_slug=new.character_slug and s.tier='base' and s.is_active=true
  on conflict (student_id,skin_slug) do nothing;
  return new;
end;
$;

revoke all on function public.grant_character_base_skin() from public,anon,authenticated;
drop trigger if exists trg_grant_character_base_skin on public.student_unlocked_characters;
create trigger trg_grant_character_base_skin
after insert on public.student_unlocked_characters
for each row execute function public.grant_character_base_skin();

-- Backfill base skins for any mini avatars already unlocked before this migration.
insert into public.student_unlocked_skins(student_id,skin_slug,source_achievement_slug)
select uc.student_id,s.slug,uc.source_achievement_slug
from public.student_unlocked_characters uc
join public.avatar_skins s on s.character_slug=uc.character_slug
where s.tier='base' and s.is_active=true
on conflict (student_id,skin_slug) do nothing;

create or replace function public.award_achievement_xp()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_difficulty text;
  v_xp integer;
begin
  if new.unlocked_at is null or old.unlocked_at is not null then return new; end if;
  if new.achievement_slug like 'xp_rank_%' then return new; end if;

  select d.difficulty into v_difficulty
  from public.achievement_definitions d
  where d.slug = new.achievement_slug;

  v_xp := case v_difficulty
    when 'easy' then 30
    when 'medium' then 100
    when 'hard' then 300
    when 'legendary' then 3000
    else 0
  end;

  if v_xp > 0 then
    perform public._apply_student_xp(
      new.student_id, 'achievement', new.achievement_slug, v_xp,
      jsonb_build_object('achievement_slug',new.achievement_slug,'difficulty',v_difficulty)
    );
  end if;
  return new;
end;
$$;

create or replace function public.sync_student_xp_avatar_rewards(p_student_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_xp bigint := 0;
  v_rank record;
begin
  if p_student_id is null then return; end if;

  select coalesce(total_xp,0) into v_xp
  from public.student_xp_accounts where student_id=p_student_id;

  for v_rank in
    select slug,threshold
    from public.achievement_definitions
    where slug in ('xp_rank_silver_outfit','xp_rank_platinum_outfit','xp_rank_mythical_outfit')
  loop
    insert into public.student_achievements
      (student_id,achievement_slug,progress,unlocked_at,updated_at)
    values (
      p_student_id,v_rank.slug,least(v_xp,v_rank.threshold),
      case when v_xp>=v_rank.threshold then now() else null end,now()
    )
    on conflict (student_id,achievement_slug) do update
      set progress=greatest(public.student_achievements.progress,excluded.progress),
          unlocked_at=coalesce(public.student_achievements.unlocked_at,excluded.unlocked_at),
          updated_at=now();
  end loop;

  insert into public.student_unlocked_skins
    (student_id,skin_slug,source_achievement_slug)
  select distinct p_student_id,s.slug,d.slug
  from public.avatar_skins s
  join public.student_unlocked_characters uc
    on uc.student_id=p_student_id and uc.character_slug=s.character_slug
  join public.achievement_definitions d
    on (
      (s.tier='bronze' and d.slug='xp_rank_silver_outfit') or
      (s.tier='silver' and d.slug='xp_rank_platinum_outfit') or
      (s.tier='gold' and d.slug='xp_rank_mythical_outfit')
    )
  join public.student_achievements a
    on a.student_id=p_student_id and a.achievement_slug=d.slug and a.unlocked_at is not null
  where s.is_active=true
  on conflict (student_id,skin_slug) do nothing;
end;
$$;

revoke all on function public.sync_student_xp_avatar_rewards(uuid) from public,anon,authenticated;

create or replace function public.trigger_sync_student_xp_avatar_rewards()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  perform public.sync_student_xp_avatar_rewards(new.student_id);
  return new;
end;
$$;

drop trigger if exists trg_sync_student_xp_avatar_rewards on public.student_xp_accounts;
create trigger trg_sync_student_xp_avatar_rewards
after insert or update of total_xp on public.student_xp_accounts
for each row execute function public.trigger_sync_student_xp_avatar_rewards();

do $$
declare r record;
begin
  for r in select id from public.profiles where role::text='student' and grade in (9,11)
  loop
    perform public.refresh_student_rewards(r.id);
    perform public.sync_student_xp_avatar_rewards(r.id);
  end loop;
end;
$$;

commit;

-- Rank thresholds: Basic 0; Bronze 7,500; Silver 25,000; Gold 50,000;
-- Platinum 80,000; Diamond 110,000; Elite 150,000; Mythical 240,000.
-- Outfit unlocks: Bronze at 25,000; Silver at 80,000; Gold at 240,000.
