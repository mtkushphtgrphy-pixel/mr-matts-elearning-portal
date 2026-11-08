-- Global student-portal maintenance switch.
-- Only teacher accounts may change the switch. Authenticated students may read its status.
create table if not exists public.portal_maintenance (
  id integer primary key default 1 check (id = 1),
  enabled boolean not null default false,
  message text not null default 'Our learning portal is temporarily undergoing maintenance. Please check back soon.',
  updated_at timestamptz not null default now(),
  updated_by uuid references auth.users(id)
);

insert into public.portal_maintenance (id, enabled)
values (1, false)
on conflict (id) do nothing;

alter table public.portal_maintenance enable row level security;
revoke all on public.portal_maintenance from anon, authenticated;

create or replace function public.get_portal_maintenance_status()
returns table (enabled boolean, message text, updated_at timestamptz)
language sql
stable
security definer
set search_path = public, auth
as $$
  select m.enabled, m.message, m.updated_at
  from public.portal_maintenance m
  where m.id = 1
    and auth.uid() is not null
    and exists (
      select 1 from public.profiles p
      where p.id = auth.uid()
        and p.role in ('student','teacher')
    );
$$;

create or replace function public.set_portal_maintenance_mode(
  p_enabled boolean,
  p_message text default null
)
returns void
language plpgsql
security definer
set search_path = public, auth
as $$
begin
  if not exists (
    select 1 from public.profiles p
    where p.id = auth.uid()
      and p.role = 'teacher'
  ) then
    raise exception 'Only teachers can change portal maintenance mode'
      using errcode = '42501';
  end if;

  insert into public.portal_maintenance (id, enabled, message, updated_at, updated_by)
  values (
    1,
    coalesce(p_enabled, false),
    coalesce(
      nullif(left(trim(p_message), 300), ''),
      'Our learning portal is temporarily undergoing maintenance. Please check back soon.'
    ),
    now(),
    auth.uid()
  )
  on conflict (id) do update set
    enabled = excluded.enabled,
    message = excluded.message,
    updated_at = now(),
    updated_by = auth.uid();
end;
$$;

revoke all on function public.get_portal_maintenance_status() from public, anon;
revoke all on function public.set_portal_maintenance_mode(boolean, text) from public, anon;
grant execute on function public.get_portal_maintenance_status() to authenticated;
grant execute on function public.set_portal_maintenance_mode(boolean, text) to authenticated;
