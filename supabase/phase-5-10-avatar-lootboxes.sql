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
 cost_xp integer not null check(cost_xp>0),
 bonus_xp_chance numeric(12,8) not null check(bonus_xp_chance between 0 and 100),
 bronze_pct numeric(12,8) not null,
 silver_pct numeric(12,8) not null,
 gold_pct numeric(12,8) not null,
 platinum_pct numeric(12,8) not null,
 diamond_pct numeric(12,8) not null,
 elite_pct numeric(12,8) not null,
 mythical_pct numeric(12,8) not null,
 display_order integer not null,
 is_active boolean not null default true,
 check(round(bronze_pct+silver_pct+gold_pct+platinum_pct+diamond_pct+elite_pct+mythical_pct,6)=100)
);
insert into public.avatar_lootbox_catalog
(chest_slug,chest_name,cost_xp,bonus_xp_chance,bronze_pct,silver_pct,gold_pct,platinum_pct,diamond_pct,elite_pct,mythical_pct,display_order)
values
 ('basic','Basic Chest',2500,20,75,20,4.9,0.099,0.0009,0.000095,0.000005,1),
 ('gold','Gold Chest',7500,30,45,40,13,1.8,0.15,0.009,0.001,2),
 ('royal','Royal Chest',13000,40,25,40,27,6.5,1.3,0.18,0.02,3),
 ('legendary','Legendary Chest',22500,50,10,25,35,20,7,2.5,0.5,4),
 ('prestige','Prestige Chest',45000,65,2,8,20,30,22,13,5,5)
on conflict(chest_slug) do update set chest_name=excluded.chest_name,cost_xp=excluded.cost_xp,
 bonus_xp_chance=excluded.bonus_xp_chance,bronze_pct=excluded.bronze_pct,silver_pct=excluded.silver_pct,
 gold_pct=excluded.gold_pct,platinum_pct=excluded.platinum_pct,diamond_pct=excluded.diamond_pct,
 elite_pct=excluded.elite_pct,mythical_pct=excluded.mythical_pct,display_order=excluded.display_order,is_active=true;

create table if not exists public.student_lootbox_openings (
 id uuid primary key default gen_random_uuid(),
 student_id uuid not null references public.profiles(id) on delete cascade,
 chest_slug text not null references public.avatar_lootbox_catalog(chest_slug),
 chest_cost integer not null,
 rarity text not null check(rarity in ('bronze','silver','gold','platinum','diamond','elite','mythical')),
 variant_slug text not null references public.avatar_character_variants(slug),
 duplicate boolean not null default false,
 duplicate_refund integer not null default 0,
 bonus_xp integer not null default 0,
 created_at timestamptz not null default now()
);
create index if not exists student_lootbox_openings_student_recent_idx
 on public.student_lootbox_openings(student_id,created_at desc);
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
declare v_uid uuid:=auth.uid(); v_balance bigint; v_total bigint; v_owned jsonb;
begin
 if v_uid is null then raise exception 'Authentication required'; end if;
 if not exists(select 1 from public.profiles where id=v_uid and role::text='student') then raise exception 'Student access required'; end if;
 select coalesce(xp_balance,0),coalesce(total_xp,0) into v_balance,v_total
 from public.student_xp_accounts where student_id=v_uid;
 select coalesce(jsonb_agg(variant_slug),'[]'::jsonb) into v_owned
 from public.student_unlocked_character_variants where student_id=v_uid;
 return jsonb_build_object('xp_balance',coalesce(v_balance,0),'xp_total',coalesce(v_total,0),'owned_variants',coalesce(v_owned,'[]'::jsonb));
end; $$;
revoke all on function public.get_my_lootbox_status() from public,anon;
grant execute on function public.get_my_lootbox_status() to authenticated;

create or replace function public.open_my_lootbox(p_chest_slug text)
returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare
 v_uid uuid:=auth.uid(); c public.avatar_lootbox_catalog%rowtype;
 v_roll numeric; v_sum numeric:=0; v_rarity text; v_variant public.avatar_character_variants%rowtype;
 v_duplicate boolean; v_refund integer; v_bonus integer:=0; v_balance bigint; v_total bigint;
begin
 if v_uid is null then raise exception 'Authentication required'; end if;
 if not exists(select 1 from public.profiles where id=v_uid and role::text='student') then raise exception 'Student access required'; end if;
 select * into c from public.avatar_lootbox_catalog where chest_slug=p_chest_slug and is_active=true;
 if not found then raise exception 'This chest is unavailable'; end if;
 insert into public.student_xp_accounts(student_id,total_xp,xp_balance) values(v_uid,0,0) on conflict(student_id) do nothing;
 select xp_balance into v_balance from public.student_xp_accounts where student_id=v_uid for update;
 if v_balance<c.cost_xp then raise exception 'Not enough XP to open this chest'; end if;
 update public.student_xp_accounts set xp_balance=xp_balance-c.cost_xp,updated_at=now() where student_id=v_uid;

 v_roll:=random()*100;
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

 if random()*100<c.bonus_xp_chance then v_bonus:=floor(100+random()*9901)::integer; end if;
 if v_bonus>0 then
   insert into public.student_xp_ledger(student_id,source_type,source_key,xp_awarded,details)
   values(v_uid,'customization','lootbox-bonus:'||gen_random_uuid()::text,v_bonus,
     jsonb_build_object('chest',c.chest_slug,'kind','lootbox_bonus'));
   update public.student_xp_accounts set total_xp=total_xp+v_bonus,updated_at=now() where student_id=v_uid;
 end if;
 update public.student_xp_accounts set xp_balance=xp_balance+v_refund,updated_at=now()
 where student_id=v_uid returning xp_balance,total_xp into v_balance,v_total;

 insert into public.student_lootbox_openings(student_id,chest_slug,chest_cost,rarity,variant_slug,duplicate,duplicate_refund,bonus_xp)
 values(v_uid,c.chest_slug,c.cost_xp,v_rarity,v_variant.slug,v_duplicate,v_refund,v_bonus);

 return jsonb_build_object(
  'chest_slug',c.chest_slug,'chest_name',c.chest_name,'chest_cost',c.cost_xp,
  'rarity',v_rarity,'variant_slug',v_variant.slug,'character_slug',v_variant.character_slug,
  'variant_name',v_variant.display_name,'asset_path',v_variant.asset_path,
  'duplicate',v_duplicate,'duplicate_refund',v_refund,'bonus_xp',v_bonus,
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
