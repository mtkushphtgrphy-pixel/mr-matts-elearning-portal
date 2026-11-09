-- Chunk 6: secure, student-scoped Helix wallet transaction history.
create or replace function public.get_my_helix_history(p_limit integer default 25)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $function$
declare
  v_uid uuid := auth.uid();
  v_rows jsonb;
  v_limit integer := greatest(1, least(coalesce(p_limit,25),50));
begin
  if v_uid is null then raise exception 'Authentication required'; end if;
  if not exists (
    select 1 from public.profiles
    where id = v_uid and role::text = 'student' and grade in (9,11)
  ) then
    raise exception 'Student access required';
  end if;

  with history_rows as (
    select
      l.id,
      l.created_at,
      l.amount::bigint as amount,
      l.source_type as entry_type,
      null::text as chest_slug,
      null::bigint as balance_after,
      l.details
    from public.student_helix_ledger l
    where l.student_id = v_uid

    union all

    select
      t.id,
      t.created_at,
      t.amount::bigint as amount,
      t.transaction_type as entry_type,
      t.chest_slug,
      t.balance_after,
      t.details
    from public.student_helix_transactions t
    where t.student_id = v_uid
  )
  select coalesce(
    jsonb_agg(
      jsonb_build_object(
        'id', h.id,
        'created_at', h.created_at,
        'amount', h.amount,
        'entry_type', h.entry_type,
        'chest_slug', h.chest_slug,
        'balance_after', h.balance_after,
        'details', h.details
      ) order by h.created_at desc
    ),
    '[]'::jsonb
  )
  into v_rows
  from (
    select * from history_rows
    order by created_at desc, id desc
    limit v_limit
  ) h;

  return v_rows;
end;
$function$;

revoke all on function public.get_my_helix_history(integer) from public, anon;
grant execute on function public.get_my_helix_history(integer) to authenticated;
