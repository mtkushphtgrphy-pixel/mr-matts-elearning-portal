-- Helix shop purchases: server-priced, atomic, idempotent, and permanently ledgered.
create table if not exists public.student_helix_transactions (
  id uuid primary key default gen_random_uuid(),
  student_id uuid not null references public.profiles(id) on delete cascade,
  request_id uuid not null,
  transaction_type text not null check (transaction_type in ('chest_purchase','chest_refund','teacher_adjustment')),
  chest_slug text,
  amount bigint not null check (amount <> 0),
  balance_after bigint not null check (balance_after >= 0),
  details jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  unique(student_id, request_id)
);
create index if not exists student_helix_transactions_student_created_idx
  on public.student_helix_transactions(student_id, created_at desc);
alter table public.student_helix_transactions enable row level security;
revoke all on public.student_helix_transactions from anon, authenticated;

create or replace function public.purchase_lootbox_with_helixes(
  p_chest_slug text,
  p_request_id uuid
) returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $function$
declare
  v_uid uuid := auth.uid();
  v_cost integer;
  v_balance bigint;
  v_existing public.student_helix_transactions%rowtype;
begin
  if v_uid is null then raise exception 'Authentication required'; end if;
  if p_request_id is null then raise exception 'Purchase request ID is required'; end if;
  if not exists (
    select 1 from public.profiles
    where id = v_uid and role::text = 'student' and grade in (9,11)
  ) then raise exception 'Student access required'; end if;

  v_cost := case p_chest_slug
    when 'basic' then 2
    when 'gold' then 4
    when 'royal' then 7
    when 'legendary' then 11
    when 'prestige' then 16
    else null
  end;
  if v_cost is null then raise exception 'This chest cannot be purchased with Helixes'; end if;
  if not exists (
    select 1 from public.avatar_lootbox_catalog
    where chest_slug = p_chest_slug and is_active
  ) then raise exception 'This chest is currently unavailable'; end if;

  insert into public.student_helix_accounts(student_id,balance,lifetime_earned,updated_at)
  values(v_uid,0,0,now())
  on conflict(student_id) do nothing;

  select balance into v_balance
  from public.student_helix_accounts
  where student_id = v_uid
  for update;

  select * into v_existing
  from public.student_helix_transactions
  where student_id = v_uid and request_id = p_request_id;

  if found then
    return jsonb_build_object(
      'success',true,'already_processed',true,'chest_slug',v_existing.chest_slug,
      'cost',abs(v_existing.amount),'helix_balance',v_existing.balance_after
    );
  end if;

  if v_balance < v_cost then
    raise exception 'Not enough Helixes. You need % and have %',v_cost,v_balance;
  end if;

  update public.student_helix_accounts
  set balance = balance - v_cost, updated_at = now()
  where student_id = v_uid
  returning balance into v_balance;

  insert into public.student_lootbox_inventory(student_id,chest_slug,quantity,updated_at)
  values(v_uid,p_chest_slug,1,now())
  on conflict(student_id,chest_slug)
  do update set quantity = public.student_lootbox_inventory.quantity + 1, updated_at = now();

  insert into public.student_helix_transactions(
    student_id,request_id,transaction_type,chest_slug,amount,balance_after,details
  ) values (
    v_uid,p_request_id,'chest_purchase',p_chest_slug,-v_cost,v_balance,
    jsonb_build_object('currency','helix','price',v_cost,'delivery','chest_inventory')
  );

  return jsonb_build_object(
    'success',true,'already_processed',false,'chest_slug',p_chest_slug,
    'cost',v_cost,'helix_balance',v_balance
  );
end;
$function$;

revoke all on function public.purchase_lootbox_with_helixes(text,uuid) from public, anon;
grant execute on function public.purchase_lootbox_with_helixes(text,uuid) to authenticated;
