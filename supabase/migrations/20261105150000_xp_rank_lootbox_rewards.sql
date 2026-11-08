-- Rank milestone lootbox rewards and free chest inventory.
-- Each rank is awarded once per student; rewards are server-authoritative.
begin;

create table if not exists public.student_lootbox_inventory (
  student_id uuid not null references public.profiles(id) on delete cascade,
  chest_slug text not null references public.avatar_lootbox_catalog(chest_slug),
  quantity integer not null default 0 check (quantity > 0),
  updated_at timestamptz not null default now(),
  primary key (student_id, chest_slug)
);
alter table public.student_lootbox_inventory enable row level security;
drop policy if exists student_read_own_lootbox_inventory on public.student_lootbox_inventory;
create policy student_read_own_lootbox_inventory on public.student_lootbox_inventory
  for select to authenticated using (student_id=auth.uid());
revoke all on public.student_lootbox_inventory from anon, authenticated;
grant select on public.student_lootbox_inventory to authenticated;

create table if not exists public.student_xp_rank_chest_rewards (
  id uuid primary key default gen_random_uuid(),
  student_id uuid not null references public.profiles(id) on delete cascade,
  rank_slug text not null check (rank_slug in ('bronze','silver','gold','platinum','diamond','elite','mythical')),
  xp_threshold bigint not null,
  chest_rewards jsonb not null,
  awarded_at timestamptz not null default now(),
  unique(student_id, rank_slug)
);
alter table public.student_xp_rank_chest_rewards enable row level security;
drop policy if exists student_read_own_rank_chest_rewards on public.student_xp_rank_chest_rewards;
create policy student_read_own_rank_chest_rewards on public.student_xp_rank_chest_rewards
  for select to authenticated using (student_id=auth.uid());
revoke all on public.student_xp_rank_chest_rewards from anon, authenticated;
grant select on public.student_xp_rank_chest_rewards to authenticated;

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
      ('bronze',7500::bigint,'{"basic":1}'::jsonb),
      ('silver',25000::bigint,'{"basic":1}'::jsonb),
      ('gold',50000::bigint,'{"basic":1}'::jsonb),
      ('platinum',80000::bigint,'{"gold":1,"basic":1}'::jsonb),
      ('diamond',110000::bigint,'{"royal":1,"gold":2}'::jsonb),
      ('elite',150000::bigint,'{"legendary":2}'::jsonb),
      ('mythical',240000::bigint,'{"prestige":3}'::jsonb)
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

create or replace function public.trigger_award_student_xp_rank_chests()
returns trigger language plpgsql security definer set search_path=public,pg_temp as $$
begin
  perform public.award_student_xp_rank_chests(new.student_id,new.total_xp);
  return new;
end; $$;
revoke all on function public.trigger_award_student_xp_rank_chests() from public,anon,authenticated;
drop trigger if exists trg_award_student_xp_rank_chests on public.student_xp_accounts;
create trigger trg_award_student_xp_rank_chests
after insert or update of total_xp on public.student_xp_accounts
for each row execute function public.trigger_award_student_xp_rank_chests();

-- Backfill eligible students too; unique rank records prevent duplicate grants.
do $$
declare r record;
begin
  for r in select student_id,total_xp from public.student_xp_accounts where total_xp>=7500
  loop
    perform public.award_student_xp_rank_chests(r.student_id,r.total_xp);
  end loop;
end; $$;

create or replace function public.get_my_lootbox_status()
returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare
  v_uid uuid:=auth.uid();
  v_balance bigint;
  v_total bigint;
  v_owned jsonb;
  v_inventory jsonb;
  v_free_claimed boolean;
  v_next_free timestamptz;
begin
  if v_uid is null then raise exception 'Authentication required'; end if;
  if not exists(select 1 from public.profiles where id=v_uid and role::text='student') then raise exception 'Student access required'; end if;
  select coalesce(xp_balance,0),coalesce(total_xp,0) into v_balance,v_total
    from public.student_xp_accounts where student_id=v_uid;
  select coalesce(jsonb_agg(variant_slug),'[]'::jsonb) into v_owned
    from public.student_unlocked_character_variants where student_id=v_uid;
  select coalesce(jsonb_object_agg(chest_slug,quantity),'{}'::jsonb) into v_inventory
    from public.student_lootbox_inventory where student_id=v_uid and quantity>0;
  select max(created_at)+interval '24 hours' into v_next_free
    from public.student_lootbox_openings where student_id=v_uid and chest_slug='free';
  v_free_claimed:=v_next_free is not null and now()<v_next_free;
  return jsonb_build_object(
    'xp_balance',coalesce(v_balance,0),'xp_total',coalesce(v_total,0),
    'owned_variants',coalesce(v_owned,'[]'::jsonb),
    'chest_inventory',coalesce(v_inventory,'{}'::jsonb),
    'free_claimed',coalesce(v_free_claimed,false),'free_available_at',v_next_free
  );
end; $$;
revoke all on function public.get_my_lootbox_status() from public,anon;
grant execute on function public.get_my_lootbox_status() to authenticated;

create or replace function public.open_my_lootbox(p_chest_slug text)
returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare
 v_uid uuid:=auth.uid(); c public.avatar_lootbox_catalog%rowtype;
 v_roll numeric; v_sum numeric:=0; v_rarity text; v_variant public.avatar_character_variants%rowtype;
 v_duplicate boolean:=false; v_refund integer:=0; v_xp_prize integer:=0;
 v_weight_sum numeric:=0; v_weight_roll numeric; v_weight record;
 v_balance bigint; v_total bigint; v_inventory_count integer:=0; v_is_rank_reward boolean:=false; v_open_cost integer;
begin
 -- XP-only outcomes intentionally have no avatar. Initialize the composite
 -- variable so v_variant.slug/name/etc. safely evaluate to NULL in that case.
 v_variant := null;

 if v_uid is null then raise exception 'Authentication required'; end if;
 if not exists(select 1 from public.profiles where id=v_uid and role::text='student') then raise exception 'Student access required'; end if;
 select * into c from public.avatar_lootbox_catalog where chest_slug=p_chest_slug and is_active=true;
 if not found then raise exception 'This chest is unavailable'; end if;
 insert into public.student_xp_accounts(student_id,total_xp,xp_balance) values(v_uid,0,0) on conflict(student_id) do nothing;
 select xp_balance into v_balance from public.student_xp_accounts where student_id=v_uid for update;
 select coalesce(quantity,0) into v_inventory_count from public.student_lootbox_inventory where student_id=v_uid and chest_slug=p_chest_slug for update;
 v_inventory_count:=coalesce(v_inventory_count,0);
 v_is_rank_reward:=v_inventory_count>0;
 v_open_cost:=case when v_is_rank_reward then 0 else c.cost_xp end;
 if v_is_rank_reward then
   update public.student_lootbox_inventory set quantity=quantity-1,updated_at=now()
   where student_id=v_uid and chest_slug=p_chest_slug and quantity>0;
   delete from public.student_lootbox_inventory where student_id=v_uid and chest_slug=p_chest_slug and quantity<=0;
 end if;
 if c.chest_slug='free' and exists(select 1 from public.student_lootbox_openings where student_id=v_uid and chest_slug='free' and created_at>now()-interval '24 hours') then
   raise exception 'Your next free XP chest will be available 24 hours after your previous claim';
 end if;
 if v_balance<v_open_cost then raise exception 'Not enough XP to open this chest'; end if;
 if v_open_cost>0 then
   update public.student_xp_accounts set xp_balance=xp_balance-v_open_cost,updated_at=now() where student_id=v_uid;
 end if;

 v_roll:=random()*100;
 if v_roll<c.xp_only_pct then
   v_weight_roll:=random()*100;
   for v_weight in select key,value from jsonb_each_text(c.xp_prize_weights) order by key::integer loop
     v_weight_sum:=v_weight_sum+v_weight.value::numeric;
     if v_weight_roll<v_weight_sum then
       v_xp_prize:=v_weight.key::integer;
       exit;
     end if;
   end loop;
   if v_xp_prize=0 then raise exception 'XP prize table is not configured correctly'; end if;
   insert into public.student_xp_ledger(student_id,source_type,source_key,xp_awarded,details)
   values(v_uid,'customization','lootbox-xp:'||gen_random_uuid()::text,v_xp_prize,
     jsonb_build_object('chest',c.chest_slug,'kind','lootbox_xp_prize'));
   update public.student_xp_accounts set total_xp=total_xp+v_xp_prize,updated_at=now() where student_id=v_uid;
 else
   v_roll:=((v_roll-c.xp_only_pct)/(100-c.xp_only_pct))*100;
   v_sum:=c.bronze_pct; v_rarity:='bronze';
   if v_roll>v_sum then v_sum:=v_sum+c.silver_pct; v_rarity:='silver'; end if;
   if v_roll>v_sum then v_sum:=v_sum+c.gold_pct; v_rarity:='gold'; end if;
   if v_roll>v_sum then v_sum:=v_sum+c.platinum_pct; v_rarity:='platinum'; end if;
   if v_roll>v_sum then v_sum:=v_sum+c.diamond_pct; v_rarity:='diamond'; end if;
   if v_roll>v_sum then v_sum:=v_sum+c.elite_pct; v_rarity:='elite'; end if;
   if v_roll>v_sum then v_rarity:='mythical'; end if;

   select v.* into v_variant
   from public.avatar_character_variants v
   join public.avatar_characters ch on ch.slug=v.character_slug
   where v.is_active=true and ch.is_active=true and ch.display_order between 2 and 19
     and ch.slug<>'rkbot'
     and case
       when ch.display_order between 2 and 4 then 'bronze'
       when ch.display_order between 5 and 8 then 'silver'
       when ch.display_order between 9 and 12 then 'gold'
       when ch.display_order between 13 and 15 then 'platinum'
       when ch.display_order=16 then 'diamond'
       when ch.display_order=17 then 'elite'
       when ch.display_order between 18 and 19 then 'mythical'
     end=v_rarity
   order by random() limit 1;
   if not found then raise exception 'No active avatar is configured for rarity %',v_rarity; end if;

   select exists(select 1 from public.student_unlocked_character_variants
     where student_id=v_uid and variant_slug=v_variant.slug) into v_duplicate;
   v_refund:=case when v_duplicate and not v_is_rank_reward then floor(v_open_cost*0.60)::integer else 0 end;
   if not v_duplicate then
     insert into public.student_unlocked_character_variants(student_id,variant_slug,source)
     values(v_uid,v_variant.slug,'lootbox') on conflict do nothing;
     insert into public.student_unlocked_characters(student_id,character_slug,source_achievement_slug)
     values(v_uid,v_variant.character_slug,null) on conflict do nothing;
   end if;
 end if;

 update public.student_xp_accounts set xp_balance=xp_balance+v_refund,updated_at=now()
 where student_id=v_uid returning xp_balance,total_xp into v_balance,v_total;

 insert into public.student_lootbox_openings(student_id,chest_slug,chest_cost,rarity,variant_slug,duplicate,duplicate_refund,bonus_xp,xp_prize)
 values(v_uid,c.chest_slug,v_open_cost,v_rarity,v_variant.slug,v_duplicate,v_refund,0,v_xp_prize);

 return jsonb_build_object(
  'chest_slug',c.chest_slug,'chest_name',c.chest_name,'chest_cost',v_open_cost,'free_from_inventory',v_is_rank_reward,
  'reward_type',case when v_xp_prize>0 then 'xp' else 'avatar' end,
  'rarity',v_rarity,'variant_slug',v_variant.slug,'character_slug',v_variant.character_slug,
  'variant_name',v_variant.display_name,'asset_path',v_variant.asset_path,
  'duplicate',v_duplicate,'duplicate_refund',v_refund,'bonus_xp',0,'xp_prize',v_xp_prize,
  'xp_balance',v_balance,'xp_total',v_total
 );
end; $$;


revoke all on function public.open_my_lootbox(text) from public,anon;
grant execute on function public.open_my_lootbox(text) to authenticated;

commit;
