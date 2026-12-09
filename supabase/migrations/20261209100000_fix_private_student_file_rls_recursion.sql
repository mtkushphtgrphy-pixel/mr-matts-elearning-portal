-- Break the circular RLS dependency between private distributions and recipients.
-- SECURITY DEFINER runs these narrowly scoped permission checks as the function owner.
create or replace function public.student_can_access_private_distribution(p_distribution_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.private_file_distributions d
    join public.private_file_recipients r on r.distribution_id = d.id
    where d.id = p_distribution_id
      and d.published = true
      and r.student_id = (select auth.uid())
      and (d.expires_at is null or d.expires_at > now())
  );
$$;

create or replace function public.student_can_access_private_file(p_file_path text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.private_file_distributions d
    join public.private_file_recipients r on r.distribution_id = d.id
    where d.file_path = p_file_path
      and d.published = true
      and r.student_id = (select auth.uid())
      and (d.expires_at is null or d.expires_at > now())
  );
$$;

revoke all on function public.student_can_access_private_distribution(uuid) from public, anon;
revoke all on function public.student_can_access_private_file(text) from public, anon;
grant execute on function public.student_can_access_private_distribution(uuid) to authenticated;
grant execute on function public.student_can_access_private_file(text) to authenticated;

drop policy if exists "Assigned students read private file distributions" on public.private_file_distributions;
create policy "Assigned students read private file distributions"
on public.private_file_distributions
for select to authenticated
using (public.student_can_access_private_distribution(id));

drop policy if exists "Assigned students read private student files" on storage.objects;
create policy "Assigned students read private student files"
on storage.objects
for select to authenticated
using (
  bucket_id = 'private-student-files'
  and public.student_can_access_private_file(name)
);
