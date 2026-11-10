-- Allow every non-daily-free chest tier to redeem earned/purchased inventory
-- before attempting an XP purchase. Previously only Basic and Gold were covered,
-- which caused Legendary/Royal/Prestige rank rewards to incorrectly require XP.
do $migration$
declare
  v_definition text;
  v_old text := 'if c.chest_slug in (''basic'',''gold'') then';
  v_new text := 'if c.chest_slug <> ''free'' then';
begin
  select pg_get_functiondef('public.open_my_lootbox(text)'::regprocedure)
    into v_definition;

  if position(v_old in v_definition)=0 then
    raise exception 'Expected inventory redemption condition was not found; migration stopped without changing the function';
  end if;

  v_definition := replace(v_definition,v_old,v_new);
  execute v_definition;
end;
$migration$;
