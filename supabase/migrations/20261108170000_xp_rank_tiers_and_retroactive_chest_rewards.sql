-- Approved multi-tier XP rank ladder and one-time retroactive chest rewards.
alter table public.student_xp_rank_chest_rewards
  drop constraint if exists student_xp_rank_chest_rewards_rank_slug_check;
alter table public.student_xp_rank_chest_rewards
  add constraint student_xp_rank_chest_rewards_rank_slug_check
  check (rank_slug = any (array[
    'bronze','silver','gold','platinum','diamond','elite','mythical',
    'silver-i','silver-ii','gold-i','gold-ii','platinum-i','platinum-ii',
    'diamond-i','diamond-ii','elite-i','elite-ii','mythical-i','mythical-ii',
    'ascendant-i','ascendant-ii'
  ]::text[]));

-- The previous Silver award at 75,000 XP is the same as Silver I's approved
-- reward. Rename its ledger row so the backfill cannot duplicate the Basic chest.
update public.student_xp_rank_chest_rewards
set rank_slug='silver-i', xp_threshold=75000, chest_rewards='{"basic":1}'::jsonb
where rank_slug='silver' and xp_threshold=75000;

create or replace function public.award_student_xp_rank_chests(
  p_student_id uuid, p_total_xp bigint
)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $function$
declare
  r record;
  v_reward_id uuid;
  v_chest record;
begin
  if p_student_id is null or p_total_xp is null then return; end if;

  for r in
    select * from (values
      ('silver-i',       75000::bigint,  '{"basic":1}'::jsonb),
      ('silver-ii',     110000::bigint,  '{"basic":2}'::jsonb),
      ('gold-i',        160000::bigint,  '{"gold":1}'::jsonb),
      ('gold-ii',       225000::bigint,  '{"gold":1,"basic":1}'::jsonb),
      ('platinum-i',    300000::bigint,  '{"basic":2,"gold":1}'::jsonb),
      ('platinum-ii',   390000::bigint,  '{"gold":2}'::jsonb),
      ('diamond-i',     490000::bigint,  '{"gold":2,"royal":1}'::jsonb),
      ('diamond-ii',    600000::bigint,  '{"gold":3,"royal":1}'::jsonb),
      ('elite-i',       720000::bigint,  '{"royal":2,"legendary":1}'::jsonb),
      ('elite-ii',      850000::bigint,  '{"royal":3,"legendary":1}'::jsonb),
      ('mythical-i',   1000000::bigint,  '{"legendary":2,"prestige":1}'::jsonb),
      ('mythical-ii',  1150000::bigint,  '{"legendary":3,"prestige":1}'::jsonb),
      ('ascendant-i',  1350000::bigint,  '{"prestige":2,"legendary":2}'::jsonb),
      ('ascendant-ii', 1750000::bigint,  '{"prestige":3,"legendary":2,"royal":1}'::jsonb)
    ) as ranks(rank_slug,xp_threshold,chest_rewards)
    where p_total_xp >= xp_threshold
  loop
    v_reward_id:=null;
    insert into public.student_xp_rank_chest_rewards
      (student_id,rank_slug,xp_threshold,chest_rewards)
    values (p_student_id,r.rank_slug,r.xp_threshold,r.chest_rewards)
    on conflict(student_id,rank_slug) do nothing
    returning id into v_reward_id;

    if v_reward_id is not null then
      for v_chest in select key,value from jsonb_each_text(r.chest_rewards)
      loop
        insert into public.student_lootbox_inventory
          (student_id,chest_slug,quantity,updated_at)
        values (p_student_id,v_chest.key,v_chest.value::integer,now())
        on conflict(student_id,chest_slug) do update
          set quantity=public.student_lootbox_inventory.quantity+excluded.quantity,
              updated_at=now();
      end loop;
    end if;
  end loop;
end;
$function$;

-- Internal trigger helper only; do not expose arbitrary reward granting to clients.
revoke all on function public.award_student_xp_rank_chests(uuid,bigint)
  from public, anon, authenticated;

-- Backfill every tier already reached; the unique rank ledger prevents duplicates.
select public.award_student_xp_rank_chests(student_id,total_xp)
from public.student_xp_accounts;
