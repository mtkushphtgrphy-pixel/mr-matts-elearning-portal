-- Mr. Matt's eLearning Portal 2.0
-- Phase 5.7: complete eight-rank outfit catalogue.
-- Adds one outfit slot per XP rank for every active character.
-- Artwork paths remain empty until the Step 6 AI outfit-generation workflow supplies them.
-- Safe to re-run; existing skin slugs, asset paths and student ownership are preserved.

begin;

alter table public.avatar_skins
  drop constraint if exists avatar_skins_tier_check;
alter table public.avatar_skins
  add constraint avatar_skins_tier_check
  check (tier in ('base','bronze','silver','gold','platinum','diamond','elite','mythical','special'));

alter table public.achievement_definitions
  drop constraint if exists achievement_definitions_reward_skin_tier_check;
alter table public.achievement_definitions
  add constraint achievement_definitions_reward_skin_tier_check
  check (reward_skin_tier is null or reward_skin_tier in ('bronze','silver','gold','platinum','diamond','elite','mythical','special'));

-- Connect all seven positive XP milestones to their matching outfit tier.
-- Basic is the default starter outfit and requires no XP achievement.
update public.achievement_definitions
set reward_skin_tier = case slug
  when 'xp_rank_bronze' then 'bronze'
  when 'xp_rank_silver' then 'silver'
  when 'xp_rank_gold' then 'gold'
  when 'xp_rank_platinum' then 'platinum'
  when 'xp_rank_diamond' then 'diamond'
  when 'xp_rank_elite' then 'elite'
  when 'xp_rank_mythical' then 'mythical'
  else reward_skin_tier
end
where slug in (
  'xp_rank_bronze','xp_rank_silver','xp_rank_gold','xp_rank_platinum',
  'xp_rank_diamond','xp_rank_elite','xp_rank_mythical'
);

-- Ensure every active character has exactly one active catalogue entry per rank tier.
-- Existing Bronze/Silver/Gold/Elite rows are reused, not duplicated.
insert into public.avatar_skins
  (slug,character_slug,name,tier,description,asset_path,unlock_achievement_slug,display_order,is_active)
select
  c.slug || '_' || t.tier,
  c.slug,
  t.outfit_name,
  t.tier,
  'Outfit slot reserved for this rank. Character-specific artwork will be added in Step 6.',
  '',
  t.unlock_slug,
  t.display_order,
  true
from public.avatar_characters c
cross join (values
  ('base','Basic Outfit',null::text,0),
  ('bronze','Bronze Outfit','xp_rank_bronze',1),
  ('silver','Silver Outfit','xp_rank_silver',2),
  ('gold','Gold Outfit','xp_rank_gold',3),
  ('platinum','Platinum Outfit','xp_rank_platinum',4),
  ('diamond','Diamond Outfit','xp_rank_diamond',5),
  ('elite','Elite Outfit','xp_rank_elite',6),
  ('mythical','Mythical Outfit','xp_rank_mythical',7)
) as t(tier,outfit_name,unlock_slug,display_order)
where c.is_active=true
  and not exists (
    select 1
    from public.avatar_skins existing
    where existing.character_slug=c.slug
      and existing.tier=t.tier
      and existing.is_active=true
  )
on conflict (slug) do update
set name=excluded.name,
    tier=excluded.tier,
    unlock_achievement_slug=excluded.unlock_achievement_slug,
    display_order=excluded.display_order,
    is_active=true,
    asset_path=case
      when coalesce(avatar_skins.asset_path,'')='' then excluded.asset_path
      else avatar_skins.asset_path
    end;

-- Grant each rank's outfit to students who own the corresponding character and
-- have already reached the matching XP milestone. Future XP changes use this same function.
create or replace function public.sync_student_xp_avatar_rewards(p_student_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $phase57$
declare
  v_xp bigint := 0;
  v_rank record;
begin
  if p_student_id is null then return; end if;

  select coalesce((
    select x.total_xp
    from public.student_xp_accounts x
    where x.student_id=p_student_id
  ),0) into v_xp;

  for v_rank in
    select d.slug,d.threshold
    from public.achievement_definitions d
    where d.condition_type='xp_total'
    order by d.threshold,d.slug
  loop
    insert into public.student_achievements
      (student_id,achievement_slug,progress,unlocked_at,updated_at)
    values (
      p_student_id,v_rank.slug,least(v_xp,v_rank.threshold),
      case when v_xp>=v_rank.threshold then now() else null end,now()
    )
    on conflict (student_id,achievement_slug) do update
      set progress=greatest(coalesce(public.student_achievements.progress,0),excluded.progress),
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
    on d.reward_skin_tier=s.tier and d.condition_type='xp_total'
  join public.student_achievements a
    on a.student_id=p_student_id and a.achievement_slug=d.slug and a.unlocked_at is not null
  where s.is_active=true
    and s.tier in ('bronze','silver','gold','platinum','diamond','elite','mythical')
  on conflict (student_id,skin_slug) do nothing;
end;
$phase57$;

revoke all on function public.sync_student_xp_avatar_rewards(uuid) from public,anon,authenticated;

-- If a character is unlocked after a student has already reached higher XP ranks,
-- grant that character's already-earned rank outfits immediately as well.
create or replace function public.grant_character_rank_skins()
returns trigger
language plpgsql
security definer
set search_path = public
as $phase57_grant$
begin
  insert into public.student_unlocked_skins
    (student_id,skin_slug,source_achievement_slug)
  select new.student_id,s.slug,d.slug
  from public.avatar_skins s
  join public.achievement_definitions d
    on d.reward_skin_tier=s.tier and d.condition_type='xp_total'
  join public.student_achievements a
    on a.student_id=new.student_id
   and a.achievement_slug=d.slug
   and a.unlocked_at is not null
  where s.character_slug=new.character_slug
    and s.is_active=true
    and s.tier in ('bronze','silver','gold','platinum','diamond','elite','mythical')
  on conflict (student_id,skin_slug) do nothing;
  return new;
end;
$phase57_grant$;

revoke all on function public.grant_character_rank_skins() from public,anon,authenticated;
drop trigger if exists trg_grant_character_rank_skins on public.student_unlocked_characters;
create trigger trg_grant_character_rank_skins
after insert on public.student_unlocked_characters
for each row execute function public.grant_character_rank_skins();

-- Backfill existing students without changing their XP totals or removing ownership.
do $phase57_backfill$
declare r record;
begin
  for r in
    select p.id
    from public.profiles p
    where p.role::text='student'
  loop
    perform public.sync_student_xp_avatar_rewards(r.id);
    perform public.refresh_student_avatar_unlocks(r.id);
  end loop;
end;
$phase57_backfill$;

commit;

-- Verification: each active character should have eight active rank outfits.
-- select c.slug,count(*) as active_rank_outfits
-- from public.avatar_characters c
-- join public.avatar_skins s on s.character_slug=c.slug and s.is_active=true
-- where c.is_active=true and s.tier in
-- ('base','bronze','silver','gold','platinum','diamond','elite','mythical')
-- group by c.slug order by c.slug;
