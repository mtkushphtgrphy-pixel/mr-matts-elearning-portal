-- Daily free XP chests must never spend spendable XP, regardless of the
-- catalogue cost value. They also must not generate paid duplicate refunds.
do $migration$
declare
  v_definition text;
begin
  select pg_get_functiondef('public.open_my_lootbox(text)'::regprocedure)
    into v_definition;

  if position('if not v_from_inventory and v_balance<c.cost_xp then' in v_definition)=0
     or position('if not v_from_inventory and c.cost_xp>0 then' in v_definition)=0 then
    raise exception 'Expected free-chest XP checks were not found; migration stopped';
  end if;

  v_definition := replace(
    v_definition,
    'if not v_from_inventory and v_balance<c.cost_xp then',
    'if c.chest_slug <> ''free'' and not v_from_inventory and v_balance<c.cost_xp then'
  );
  v_definition := replace(
    v_definition,
    'if not v_from_inventory and c.cost_xp>0 then',
    'if c.chest_slug <> ''free'' and not v_from_inventory and c.cost_xp>0 then'
  );
  v_definition := replace(
    v_definition,
    'when v_duplicate and not v_from_inventory then',
    'when v_duplicate and not v_from_inventory and c.chest_slug <> ''free'' then'
  );
  v_definition := replace(
    v_definition,
    'case when v_from_inventory then 0 else c.cost_xp end',
    'case when c.chest_slug=''free'' or v_from_inventory then 0 else c.cost_xp end'
  );

  execute v_definition;
end;
$migration$;
