-- Mr. Matt's eLearning Portal 2.0
-- Phase 5.2: replace legacy three-milestone outfit progression with eight XP ranks.
-- Safe to re-run. Existing student achievement and cosmetic ownership rows are preserved.

begin;

-- Canonical eight-rank milestones. Existing bronze/silver/gold skin tiers are
-- retained; their unlock points move to the new Bronze/Silver/Gold milestones.
insert into public.achievement_definitions
  (slug, name, description, category, difficulty, condition_type, threshold, reward_skin_tier, grade_scope)
values
  ('xp_rank_basic',    'Basic Rank',    'Reach Basic rank (0 XP).',          'collection','easy','xp_total',0,      null,     'shared'),
  ('xp_rank_bronze',   'Bronze Rank',   'Reach Bronze rank (7,500 XP).',     'collection','easy','xp_total',7500,   'bronze', 'shared'),
  ('xp_rank_silver',   'Silver Rank',   'Reach Silver rank (25,000 XP).',    'collection','easy','xp_total',25000,  'silver', 'shared'),
  ('xp_rank_gold',     'Gold Rank',     'Reach Gold rank (50,000 XP).',      'collection','medium','xp_total',50000, 'gold',  'shared'),
  ('xp_rank_platinum', 'Platinum Rank', 'Reach Platinum rank (80,000 XP).', 'collection','medium','xp_total',80000, null,     'shared'),
  ('xp_rank_diamond',  'Diamond Rank',  'Reach Diamond rank (110,000 XP).',  'collection','hard','xp_total',110000, null,     'shared'),
  ('xp_rank_elite',    'Elite Rank',    'Reach Elite rank (150,000 XP).',    'collection','hard','xp_total',150000, null,     'shared'),
  ('xp_rank_mythical', 'Mythical Rank', 'Reach Mythical rank (240,000 XP).','collection','legendary','xp_total',240000, null, 'shared')
on conflict (slug) do update set
  name=excluded.name,
  description=excluded.description,
  category=excluded.category,
  difficulty=excluded.difficulty,
  condition_type=excluded.condition_type,
  threshold=excluded.threshold,
  reward_skin_tier=excluded.reward_skin_tier,
  grade_scope=excluded.grade_scope;

-- Retire the former three-rule mapping. Keep the historical achievement rows
-- intact, but stop using these legacy definitions to grant future outfits.
update public.achievement_definitions
set name = case slug
      when 'xp_rank_silver_outfit' then 'Legacy Silver Outfit Milestone'
      when 'xp_rank_platinum_outfit' then 'Legacy Platinum Outfit Milestone'
      when 'xp_rank_mythical_outfit' then 'Legacy Mythical Outfit Milestone'
      else name
    end,
    description = 'Retired legacy reward rule. Replaced by the eight-rank XP progression.',
    reward_skin_tier = null
where slug in ('xp_rank_silver_outfit','xp_rank_platinum_outfit','xp_rank_mythical_outfit');

-- Point existing outfit catalogue entries at the new rank achievements.
-- This does not delete or deactivate any skin or ownership record.
update public.avatar_skins
set unlock_achievement_slug = case tier
      when 'bronze' then 'xp_rank_bronze'
      when 'silver' then 'xp_rank_silver'
      when 'gold' then 'xp_rank_gold'
      else unlock_achievement_slug
    end,
    description = case tier
      when 'bronze' then 'Bronze Outfit — unlocked at 7,500 XP (Bronze rank).'
      when 'silver' then 'Silver Outfit — unlocked at 25,000 XP (Silver rank).'
      when 'gold' then 'Gold Outfit — unlocked at 50,000 XP (Gold rank).'
      else description
    end
where tier in ('bronze','silver','gold');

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
  if p_student_id is null then
    return;
  end if;

  select coalesce(total_xp,0)
    into v_xp
  from public.student_xp_accounts
  where student_id = p_student_id;

  -- Record all eight rank milestones, including Basic at zero XP.
  for v_rank in
    select slug, threshold
    from public.achievement_definitions
    where slug in (
      'xp_rank_basic','xp_rank_bronze','xp_rank_silver','xp_rank_gold',
      'xp_rank_platinum','xp_rank_diamond','xp_rank_elite','xp_rank_mythical'
    )
    order by threshold
  loop
    insert into public.student_achievements
      (student_id, achievement_slug, progress, unlocked_at, updated_at)
    values (
      p_student_id,
      v_rank.slug,
      least(v_xp, v_rank.threshold),
      case when v_xp >= v_rank.threshold then now() else null end,
      now()
    )
    on conflict (student_id, achievement_slug) do update
      set progress = greatest(
            coalesce(public.student_achievements.progress,0),
            excluded.progress
          ),
          unlocked_at = coalesce(
            public.student_achievements.unlocked_at,
            excluded.unlocked_at
          ),
          updated_at = now();
  end loop;

  -- Grant the existing outfit tiers at the new Bronze/Silver/Gold milestones.
  -- Only already-unlocked characters receive their corresponding outfits.
  insert into public.student_unlocked_skins
    (student_id, skin_slug, source_achievement_slug)
  select distinct
    p_student_id,
    s.slug,
    d.slug
  from public.avatar_skins s
  join public.student_unlocked_characters uc
    on uc.student_id = p_student_id
   and uc.character_slug = s.character_slug
  join public.achievement_definitions d
    on d.reward_skin_tier = s.tier
   and d.slug in ('xp_rank_bronze','xp_rank_silver','xp_rank_gold')
  join public.student_achievements a
    on a.student_id = p_student_id
   and a.achievement_slug = d.slug
   and a.unlocked_at is not null
  where s.is_active = true
    and s.tier in ('bronze','silver','gold')
  on conflict (student_id, skin_slug) do nothing;
end;
$$;

revoke all on function public.sync_student_xp_avatar_rewards(uuid) from public, anon, authenticated;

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

revoke all on function public.trigger_sync_student_xp_avatar_rewards() from public, anon, authenticated;

drop trigger if exists trg_sync_student_xp_avatar_rewards on public.student_xp_accounts;
create trigger trg_sync_student_xp_avatar_rewards
after insert or update of total_xp on public.student_xp_accounts
for each row
execute function public.trigger_sync_student_xp_avatar_rewards();

-- Backfill every existing XP account so current students receive rank records
-- and any newly eligible outfits. Existing ownership is never removed.
do $$
declare
  r record;
begin
  for r in
    select student_id
    from public.student_xp_accounts
  loop
    perform public.sync_student_xp_avatar_rewards(r.student_id);
  end loop;
end;
$$;

commit;

-- Rank thresholds:
-- Basic 0 | Bronze 7,500 | Silver 25,000 | Gold 50,000
-- Platinum 80,000 | Diamond 110,000 | Elite 150,000 | Mythical 240,000
--
-- Existing skin catalogue only defines base/bronze/silver/gold outfit tiers.
-- Platinum through Mythical are tracked as rank achievements; additional
-- high-rank cosmetic tiers can be added when their assets/catalogue are ready.
