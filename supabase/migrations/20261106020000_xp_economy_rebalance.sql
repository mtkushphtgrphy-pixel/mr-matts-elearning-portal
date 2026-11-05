-- Rebalance the student XP economy and reduce achievement collection chest grants.
-- XP prices and rank rewards are enforced server-side; student.html mirrors these values.
begin;

update public.avatar_lootbox_catalog
set cost_xp = case chest_slug
  when 'basic' then 7500
  when 'gold' then 22500
  when 'royal' then 39000
  when 'legendary' then 67500
  when 'prestige' then 135000
  else cost_xp
end
where chest_slug in ('basic','gold','royal','legendary','prestige');

create or replace function public.award_student_xp_rank_chests(p_student_id uuid, p_total_xp bigint)
returns void language plpgsql security definer set search_path=public,pg_temp as $$
declare
  r record;
  v_reward_id uuid;
  v_chest record;
begin
  if p_student_id is null or p_total_xp is null then return; end if;
  for r in
    select * from (values
      ('bronze',22500::bigint,'{"basic":1}'::jsonb),
      ('silver',75000::bigint,'{"basic":1}'::jsonb),
      ('gold',150000::bigint,'{"basic":1}'::jsonb),
      ('platinum',240000::bigint,'{"gold":1}'::jsonb),
      ('diamond',330000::bigint,'{"royal":1}'::jsonb),
      ('elite',450000::bigint,'{"legendary":1}'::jsonb),
      ('mythical',720000::bigint,'{"prestige":1}'::jsonb)
    ) as ranks(rank_slug,xp_threshold,chest_rewards)
    where p_total_xp >= xp_threshold
  loop
    v_reward_id:=null;
    insert into public.student_xp_rank_chest_rewards(student_id,rank_slug,xp_threshold,chest_rewards)
    values(p_student_id,r.rank_slug,r.xp_threshold,r.chest_rewards)
    on conflict(student_id,rank_slug) do nothing
    returning id into v_reward_id;

    if v_reward_id is not null then
      for v_chest in select key,value from jsonb_each_text(r.chest_rewards)
      loop
        insert into public.student_lootbox_inventory(student_id,chest_slug,quantity,updated_at)
        values(p_student_id,v_chest.key,v_chest.value::integer,now())
        on conflict(student_id,chest_slug) do update
          set quantity=public.student_lootbox_inventory.quantity+excluded.quantity,
              updated_at=now();
      end loop;
    end if;
  end loop;
end; $$;
revoke all on function public.award_student_xp_rank_chests(uuid,bigint) from public,anon,authenticated;

-- Collection chests are now limited to three lifetime milestones per student:
-- 25 achievements = Basic, 100 = Gold, 500 = Gold.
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
      (25,'basic'::text),
      (100,'gold'::text),
      (500,'gold'::text)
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
