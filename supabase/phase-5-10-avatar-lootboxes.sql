-- Phase 5.10: server-authoritative avatar lootboxes and separate spendable/lifetime XP.
-- Additive migration. Existing XP totals, achievements and selected avatars are preserved.
begin;

alter table public.student_xp_accounts
  add column if not exists xp_balance bigint not null default 0;
update public.student_xp_accounts set xp_balance=total_xp where xp_balance=0 and total_xp>0;
alter table public.student_xp_accounts
  drop constraint if exists student_xp_accounts_xp_balance_check;
alter table public.student_xp_accounts
  add constraint student_xp_accounts_xp_balance_check check (xp_balance>=0);

create table if not exists public.student_unlocked_character_variants (
  student_id uuid not null references public.profiles(id) on delete cascade,
  variant_slug text not null references public.avatar_character_variants(slug) on update cascade on delete cascade,
  source text not null default 'lootbox' check (source in ('legacy','lootbox')),
  obtained_at timestamptz not null default now(),
  primary key(student_id,variant_slug)
);
alter table public.student_unlocked_character_variants enable row level security;
drop policy if exists student_read_own_character_variants on public.student_unlocked_character_variants;
create policy student_read_own_character_variants on public.student_unlocked_character_variants
  for select to authenticated using(student_id=auth.uid());
revoke all on public.student_unlocked_character_variants from anon,authenticated;
grant select on public.student_unlocked_character_variants to authenticated;

-- The Explorer remains the starter character; both presentation variants are granted as the starter pair.
insert into public.student_unlocked_character_variants(student_id,variant_slug,source)
select p.id,v.slug,'legacy' from public.profiles p
join public.avatar_character_variants v on v.character_slug='explorer' and v.is_active=true
where p.role::text='student' on conflict(student_id,variant_slug) do nothing;

-- Existing owned characters are grandfathered in without removing any ownership.
insert into public.student_unlocked_character_variants(student_id,variant_slug,source)
select uc.student_id,v.slug,'legacy'
from public.student_unlocked_characters uc
join public.avatar_character_variants v on v.character_slug=uc.character_slug and v.is_active=true
on conflict(student_id,variant_slug) do nothing;

-- Characters 18 and 19 are independent canonical characters with separate gender variants.
insert into public.avatar_characters(slug,name,description,display_order,is_default,is_active)
values
 ('character_17','Character 17','Elite character 17.',17,false,true),
 ('character_18','Character 18','Mythical character 18.',18,false,true),
 ('character_19','Character 19','Mythical character 19.',19,false,true)
on conflict(slug) do update set display_order=excluded.display_order,is_active=true;

insert into public.avatar_character_variants(slug,character_slug,variant_code,display_name,description,asset_path,display_order,is_active)
values
 ('character_17_m','character_17','male','Character 17 — Male','Male variant of character 17.','assets/characters/character_17_m.webp',1,true),
 ('character_17_f','character_17','female','Character 17 — Female','Female variant of character 17.','assets/characters/character_17_f.webp',2,true),
 ('character_18_m','character_18','male','Fenrik','The Wolfbound.','assets/characters/character_18_m.webp',1,true),
 ('character_18_f','character_18','female','Nyxara','The Umbral Flame.','assets/characters/character_18_f.webp',2,true),
 ('character_19_m','character_19','male','Aurelian','The Eternal Sovereign.','assets/characters/character_19_m.webp',1,true),
 ('character_19_f','character_19','female','Aurelia','The Celestial Sovereign.','assets/characters/character_19_f.webp',2,true)
on conflict(slug) do update set character_slug=excluded.character_slug,variant_code=excluded.variant_code,
 display_name=excluded.display_name,asset_path=excluded.asset_path,is_active=true;

-- Legacy avatar profile rows retain a base-skin FK for compatibility with set_my_character.
insert into public.avatar_skins(slug,character_slug,name,tier,description,asset_path,display_order,is_active)
select c.slug||'_base',c.slug,'Character artwork','base',
 'Compatibility-only character profile reference.','',0,false
from public.avatar_characters c
where c.slug in ('character_17','character_18','character_19')
on conflict(slug) do update set is_active=false,asset_path='';

-- RkBot is kept outside the numbered lootbox roster and remains achievement-only.
update public.avatar_characters set display_order=99,is_default=false,unlock_xp_threshold=null,
 unlock_achievement_count=null,unlock_achievement_slug=null where slug='rkbot';

create table if not exists public.avatar_lootbox_catalog (
 chest_slug text primary key,
 chest_name text not null,
 cost_xp integer not null check(cost_xp>=0),
 xp_only_pct numeric(12,8) not null check(xp_only_pct between 0 and 100),
 xp_prize_weights jsonb not null default '{}'::jsonb,
 bronze_pct numeric(12,8) not null,
 silver_pct numeric(12,8) not null,
 gold_pct numeric(12,8) not null,
 platinum_pct numeric(12,8) not null,
 diamond_pct numeric(12,8) not null,
 elite_pct numeric(12,8) not null,
 mythical_pct numeric(12,8) not null,
 display_order integer not null,
 is_active boolean not null default true,
 constraint avatar_lootbox_catalog_outcomes_check
 check(round(bronze_pct+silver_pct+gold_pct+platinum_pct+diamond_pct+elite_pct+mythical_pct+xp_only_pct,6)=100),
 constraint avatar_lootbox_catalog_xp_weights_check
 check(jsonb_typeof(xp_prize_weights)='object')
);
insert into public.avatar_lootbox_catalog
(chest_slug,chest_name,cost_xp,xp_only_pct,xp_prize_weights,bronze_pct,silver_pct,gold_pct,platinum_pct,diamond_pct,elite_pct,mythical_pct,display_order)
values
 ('free','Free XP Chest',0,100,'{"50":35,"100":25,"250":15,"500":10,"750":6,"1000":4,"2500":2.5,"5000":1.5,"10000":0.8,"20000":0.2}'::jsonb,0,0,0,0,0,0,0,0),
 ('basic','Basic Chest',2500,30,'{"50":30,"100":25,"250":18,"500":12,"750":7,"1000":4,"2500":2,"5000":1.2,"10000":0.7,"20000":0.1}'::jsonb,52.5,14,3.43,0.0693,0.00063,0.0000665,0.0000035,1),
 ('gold','Gold Chest',7500,25,'{"50":20,"100":20,"250":18,"500":14,"750":9,"1000":7,"2500":5,"5000":3,"10000":2.5,"20000":1.5}'::jsonb,33.76350540,30.01200480,9.75390156,1.35054022,0.11254502,0.00675270,0.00075030,2),
 ('royal','Royal Chest',13000,20,'{"50":14,"100":15,"250":16,"500":14,"750":10,"1000":9,"2500":8,"5000":6,"10000":5,"20000":3}'::jsonb,20,32,21.6,5.2,1.04,0.144,0.016,3),
 ('legendary','Legendary Chest',22500,15,'{"50":10,"100":11,"250":13,"500":13,"750":10,"1000":10,"2500":10,"5000":9,"10000":8,"20000":6}'::jsonb,8.5,21.25,29.75,17,5.95,2.125,0.425,4),
 ('prestige','Prestige Chest',45000,10,'{"50":6,"100":8,"250":10,"500":11,"750":10,"1000":11,"2500":12,"5000":12,"10000":10,"20000":10}'::jsonb,1.8,7.2,18,27,19.8,11.7,4.5,5)
on conflict(chest_slug) do update set chest_name=excluded.chest_name,cost_xp=excluded.cost_xp,
 xp_only_pct=excluded.xp_only_pct,xp_prize_weights=excluded.xp_prize_weights,
 bronze_pct=excluded.bronze_pct,silver_pct=excluded.silver_pct,gold_pct=excluded.gold_pct,
 platinum_pct=excluded.platinum_pct,diamond_pct=excluded.diamond_pct,elite_pct=excluded.elite_pct,
 mythical_pct=excluded.mythical_pct,display_order=excluded.display_order,is_active=true;

create table if not exists public.student_lootbox_openings (
 id uuid primary key default gen_random_uuid(),
 student_id uuid not null references public.profiles(id) on delete cascade,
 chest_slug text not null references public.avatar_lootbox_catalog(chest_slug),
 chest_cost integer not null,
 rarity text check(rarity in ('bronze','silver','gold','platinum','diamond','elite','mythical')),
 variant_slug text references public.avatar_character_variants(slug),
 duplicate boolean not null default false,
 duplicate_refund integer not null default 0,
 bonus_xp integer not null default 0,
 xp_prize integer not null default 0,
 constraint lootbox_opening_reward_shape_check
 check((variant_slug is not null and rarity is not null and xp_prize=0)
    or (variant_slug is null and rarity is null and xp_prize>0))
,
 created_at timestamptz not null default now()
);
create index if not exists student_lootbox_openings_student_recent_idx
 on public.student_lootbox_openings(student_id,created_at desc);
drop index if exists public.student_one_free_lootbox_per_student;
create index if not exists student_free_lootbox_cooldown_idx
 on public.student_lootbox_openings(student_id,created_at desc) where chest_slug='free';
alter table public.student_lootbox_openings enable row level security;
drop policy if exists student_read_own_lootbox_openings on public.student_lootbox_openings;
create policy student_read_own_lootbox_openings on public.student_lootbox_openings
 for select to authenticated using(student_id=auth.uid());
revoke all on public.student_lootbox_openings from anon,authenticated;
grant select on public.student_lootbox_openings to authenticated;

-- Awarded XP ledger rows also increase spendable balance. Lifetime total remains monotonic.
create or replace function public.add_xp_balance_from_ledger()
returns trigger language plpgsql security definer set search_path=public,pg_temp as $$
begin
 insert into public.student_xp_accounts(student_id,total_xp,xp_balance)
 values(new.student_id,new.xp_awarded,new.xp_awarded)
 on conflict(student_id) do update set
   xp_balance=public.student_xp_accounts.xp_balance+excluded.xp_balance,
   updated_at=now();
 return new;
end; $$;
revoke all on function public.add_xp_balance_from_ledger() from public,anon,authenticated;
drop trigger if exists trg_add_xp_balance_from_ledger on public.student_xp_ledger;
create trigger trg_add_xp_balance_from_ledger after insert on public.student_xp_ledger
 for each row execute function public.add_xp_balance_from_ledger();

-- Existing total XP is the opening spendable balance for the migration.
update public.student_xp_accounts set xp_balance=greatest(xp_balance,total_xp),updated_at=now();

create or replace function public.get_my_lootbox_status()
returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare v_uid uuid:=auth.uid(); v_balance bigint; v_total bigint; v_owned jsonb; v_free_claimed boolean; v_next_free timestamptz;
begin
 if v_uid is null then raise exception 'Authentication required'; end if;
 if not exists(select 1 from public.profiles where id=v_uid and role::text='student') then raise exception 'Student access required'; end if;
 select coalesce(xp_balance,0),coalesce(total_xp,0) into v_balance,v_total
 from public.student_xp_accounts where student_id=v_uid;
 select coalesce(jsonb_agg(variant_slug),'[]'::jsonb) into v_owned
 from public.student_unlocked_character_variants where student_id=v_uid;
 select max(created_at)+interval '24 hours' into v_next_free from public.student_lootbox_openings where student_id=v_uid and chest_slug='free';
 v_free_claimed:=v_next_free is not null and now()<v_next_free;
 return jsonb_build_object('xp_balance',coalesce(v_balance,0),'xp_total',coalesce(v_total,0),
   'owned_variants',coalesce(v_owned,'[]'::jsonb),'free_claimed',coalesce(v_free_claimed,false),
   'free_available_at',v_next_free);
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
 v_balance bigint; v_total bigint;
begin
 if v_uid is null then raise exception 'Authentication required'; end if;
 if not exists(select 1 from public.profiles where id=v_uid and role::text='student') then raise exception 'Student access required'; end if;
 select * into c from public.avatar_lootbox_catalog where chest_slug=p_chest_slug and is_active=true;
 if not found then raise exception 'This chest is unavailable'; end if;
 insert into public.student_xp_accounts(student_id,total_xp,xp_balance) values(v_uid,0,0) on conflict(student_id) do nothing;
 select xp_balance into v_balance from public.student_xp_accounts where student_id=v_uid for update;
 if c.chest_slug='free' and exists(select 1 from public.student_lootbox_openings where student_id=v_uid and chest_slug='free' and created_at>now()-interval '24 hours') then
   raise exception 'Your next free XP chest will be available 24 hours after your previous claim';
 end if;
 if v_balance<c.cost_xp then raise exception 'Not enough XP to open this chest'; end if;
 if c.cost_xp>0 then
   update public.student_xp_accounts set xp_balance=xp_balance-c.cost_xp,updated_at=now() where student_id=v_uid;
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
   v_refund:=case when v_duplicate then floor(c.cost_xp*0.60)::integer else 0 end;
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
 values(v_uid,c.chest_slug,c.cost_xp,v_rarity,v_variant.slug,v_duplicate,v_refund,0,v_xp_prize);

 return jsonb_build_object(
  'chest_slug',c.chest_slug,'chest_name',c.chest_name,'chest_cost',c.cost_xp,
  'reward_type',case when v_xp_prize>0 then 'xp' else 'avatar' end,
  'rarity',v_rarity,'variant_slug',v_variant.slug,'character_slug',v_variant.character_slug,
  'variant_name',v_variant.display_name,'asset_path',v_variant.asset_path,
  'duplicate',v_duplicate,'duplicate_refund',v_refund,'bonus_xp',0,'xp_prize',v_xp_prize,
  'xp_balance',v_balance,'xp_total',v_total
 );
end; $$;
revoke all on function public.open_my_lootbox(text) from public,anon;
grant execute on function public.open_my_lootbox(text) to authenticated;


create or replace function public.set_my_character(p_character_slug text,p_variant_slug text)
returns boolean language plpgsql security definer set search_path=public as $equip$
declare v_uid uuid:=auth.uid();
begin
 if v_uid is null then raise exception 'Authentication required'; end if;
 if not exists(select 1 from public.student_unlocked_character_variants
   where student_id=v_uid and variant_slug=p_variant_slug) then
   raise exception 'That individual character variant has not been collected yet';
 end if;
 if not exists(select 1 from public.avatar_character_variants
   where slug=p_variant_slug and character_slug=p_character_slug and is_active=true) then
   raise exception 'That character variant is unavailable';
 end if;
 insert into public.student_avatar_profiles(student_id,selected_character_slug,selected_skin_slug,selected_variant_slug,updated_at)
 values(v_uid,p_character_slug,p_character_slug||'_base',p_variant_slug,now())
 on conflict(student_id) do update set selected_character_slug=excluded.selected_character_slug,
 selected_skin_slug=excluded.selected_skin_slug,selected_variant_slug=excluded.selected_variant_slug,updated_at=now();
 return true;
end; $equip$;
revoke all on function public.set_my_character(text,text) from public,anon;
grant execute on function public.set_my_character(text,text) to authenticated;

-- Keep the old unlock refresh from granting numbered characters through XP or achievements.
create or replace function public.refresh_student_avatar_unlocks(p_student_id uuid)
returns void language plpgsql security definer set search_path=public as $lootbox$
declare v_grade text; v_total integer; v_done integer;
begin
 if p_student_id is null then return; end if;
 select grade::text into v_grade from public.profiles where id=p_student_id and role::text='student';
 if not found then return; end if;
 -- RkBot remains the sole achievement-completion character.
 select count(*)::integer,count(*) filter(where a.unlocked_at is not null)::integer
 into v_total,v_done
 from public.achievement_definitions d
 left join public.student_achievements a on a.student_id=p_student_id and a.achievement_slug=d.slug
 where d.grade_scope='shared' or d.grade_scope=v_grade;
 if v_total>0 and v_done=v_total then
   insert into public.student_unlocked_characters(student_id,character_slug,source_achievement_slug)
   values(p_student_id,'rkbot',null) on conflict do nothing;
   insert into public.student_unlocked_character_variants(student_id,variant_slug,source)
   select p_student_id,v.slug,'legacy' from public.avatar_character_variants v
   where v.character_slug='rkbot' and v.is_active=true on conflict do nothing;
 end if;
 -- Preserve the starter pair for students created after this migration.
 insert into public.student_unlocked_character_variants(student_id,variant_slug,source)
 select p_student_id,v.slug,'legacy' from public.avatar_character_variants v
 where v.character_slug='explorer' and v.is_active=true on conflict do nothing;
end; $lootbox$;
revoke all on function public.refresh_student_avatar_unlocks(uuid) from public,anon,authenticated;

commit;

-- Probability values are server-enforced. Each opening always awards one avatar.
-- Bonus XP is an independent roll, 100–10,000 XP. Duplicate avatar refund is 60% of chest cost.
