-- Mr. Matt's eLearning Portal 2.0
-- Phase 3E: revised character collection and Bronze/Silver/Gold/Elite avatar progression.
-- Requires Phase 1, Phase 2A, Phase 2C and Phase 3D migrations.
-- Safe to run more than once.

begin;

-- Replace the old Diamond label with the new Elite tier while retaining
-- existing skin slugs so equipped/unlocked student records remain valid.
alter table public.achievement_definitions
  drop constraint if exists achievement_definitions_reward_skin_tier_check;
alter table public.achievement_definitions
  add constraint achievement_definitions_reward_skin_tier_check
  check (reward_skin_tier is null or reward_skin_tier in ('bronze','silver','gold','elite','special'));

alter table public.avatar_skins
  drop constraint if exists avatar_skins_tier_check;
alter table public.avatar_skins
  add constraint avatar_skins_tier_check
  check (tier in ('base','bronze','silver','gold','elite','special'));

update public.achievement_definitions
set reward_skin_tier = 'elite'
where reward_skin_tier = 'diamond';

update public.avatar_skins
set tier = 'elite',
    name = 'Elite Outfit',
    description = 'The highest character outfit tier, earned through 500 revision questions.',
    display_order = 4,
    is_active = true
where tier = 'diamond';

-- Retire the old low-threshold outfit rewards. Historical unlocked outfits
-- remain in each student's collection, but new rewards use the new ladder.
update public.achievement_definitions
set reward_skin_tier = null
where slug in ('revision_bronze_3','revision_silver_7','revision_gold_15','revision_diamond_30');

insert into public.achievement_definitions
  (slug,name,description,category,difficulty,condition_type,threshold,reward_skin_tier)
values
  ('avatar_bronze_25','Bronze Adventurer','Practise 25 revision questions to earn Bronze outfits.','collection','easy','revision_questions',25,'bronze'),
  ('avatar_silver_100','Silver Adventurer','Practise 100 revision questions to earn Silver outfits.','collection','medium','revision_questions',100,'silver'),
  ('avatar_gold_250','Gold Adventurer','Practise 250 revision questions to earn Gold outfits.','collection','hard','revision_questions',250,'gold'),
  ('avatar_elite_500','Elite Adventurer','Practise 500 revision questions to earn Elite outfits.','collection','legendary','revision_questions',500,'elite')
on conflict (slug) do update set
  name=excluded.name,
  description=excluded.description,
  category=excluded.category,
  difficulty=excluded.difficulty,
  condition_type=excluded.condition_type,
  threshold=excluded.threshold,
  reward_skin_tier=excluded.reward_skin_tier;

-- Make character collection unlocks meaningful long-term milestones.
update public.achievement_definitions
set name='The Inventor',
    description='Practise 100 revision questions to unlock The Scientist.',
    category='collection',
    difficulty='medium',
    condition_type='revision_questions',
    threshold=100,
    reward_skin_tier=null
where slug='unlock_scientist';

update public.achievement_definitions
set name='The Defender',
    description='Complete 10 exam simulations to unlock The Guardian.',
    category='collection',
    difficulty='hard',
    condition_type='exam_simulations',
    threshold=10,
    reward_skin_tier=null
where slug='unlock_guardian';

update public.achievement_definitions
set name='The Spellcaster',
    description='Master 10 different topics to unlock The Enchanter.',
    category='collection',
    difficulty='hard',
    condition_type='mastered_topics',
    threshold=10,
    reward_skin_tier=null
where slug='unlock_enchanter';

update public.avatar_characters
set name='The Explorer',
    description='An 18th-century sea captain with a naval coat, tricorn hat and compass, ready to chart new knowledge.',
    is_default=true,
    display_order=1,
    is_active=true
where slug='explorer';

update public.avatar_characters
set name='The Scientist',
    description='An eccentric mad scientist with wild hair, goggles and a laboratory coat.',
    unlock_achievement_slug='unlock_scientist',
    is_default=false,
    display_order=2,
    is_active=true
where slug='scientist';

update public.avatar_characters
set name='The Guardian',
    description='A courageous knight in full armour, carrying a sword and shield.',
    unlock_achievement_slug='unlock_guardian',
    is_default=false,
    display_order=3,
    is_active=true
where slug='guardian';

update public.avatar_characters
set name='The Enchanter',
    description='A mysterious wizard in enchanted robes, carrying a magical wand.',
    unlock_achievement_slug='unlock_enchanter',
    is_default=false,
    display_order=4,
    is_active=true
where slug='enchanter';

-- Ensure every character has the new Elite outfit and correct tier names.
insert into public.avatar_skins
  (slug,character_slug,name,tier,description,unlock_achievement_slug,display_order,is_active)
select c.slug||'_elite',c.slug,'Elite Outfit','elite',
       'The highest character outfit tier, earned through 500 revision questions.',
       'avatar_elite_500',4,true
from public.avatar_characters c
where c.slug in ('explorer','scientist','guardian','enchanter')
on conflict (slug) do update set
  name=excluded.name,
  tier='elite',
  description=excluded.description,
  unlock_achievement_slug=excluded.unlock_achievement_slug,
  display_order=4,
  is_active=true;

-- Align each tier outfit with its matching lifetime-question milestone.
update public.avatar_skins s
set name=case s.tier
      when 'bronze' then 'Bronze Outfit'
      when 'silver' then 'Silver Outfit'
      when 'gold' then 'Gold Outfit'
      when 'elite' then 'Elite Outfit'
      else s.name end,
    description=case s.tier
      when 'bronze' then 'Bronze-accented character outfit, earned at 25 revision questions.'
      when 'silver' then 'Silver-accented character outfit, earned at 100 revision questions.'
      when 'gold' then 'Gold-accented character outfit, earned at 250 revision questions.'
      when 'elite' then 'Elite character outfit, earned at 500 revision questions.'
      else s.description end,
    unlock_achievement_slug=case s.tier
      when 'bronze' then 'avatar_bronze_25'
      when 'silver' then 'avatar_silver_100'
      when 'gold' then 'avatar_gold_250'
      when 'elite' then 'avatar_elite_500'
      else s.unlock_achievement_slug end,
    display_order=case s.tier
      when 'bronze' then 1 when 'silver' then 2 when 'gold' then 3 when 'elite' then 4 else s.display_order end
where s.character_slug in ('explorer','scientist','guardian','enchanter')
  and s.tier in ('bronze','silver','gold','elite');

-- Recalculate historical progress and grant any newly earned characters/outfits.
do $$
declare r record;
begin
  for r in select id from public.profiles where role::text='student'
  loop
    perform public.refresh_student_rewards(r.id);
  end loop;
end;
$$;

commit;

-- Optional verification:
-- select tier,count(*) from public.avatar_skins group by tier order by tier;
-- select slug,name,condition_type,threshold,reward_skin_tier
-- from public.achievement_definitions
-- where slug like 'avatar_%' or slug like 'unlock_%'
-- order by threshold;
