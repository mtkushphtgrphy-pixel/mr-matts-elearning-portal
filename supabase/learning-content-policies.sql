-- Mr. Matt's eLearning Portal
-- Teacher access to their own learning_content rows.
-- Run this in the Supabase SQL Editor using the project owner role.

grant usage on schema public to authenticated;
grant select, insert, update, delete on table public.learning_content to authenticated;

alter table public.learning_content enable row level security;

-- Teachers may view only content they created.
drop policy if exists "Teachers view their own learning content" on public.learning_content;
create policy "Teachers view their own learning content"
on public.learning_content
for select
to authenticated
using (
  public.current_user_role() = 'teacher'
  and created_by = auth.uid()
);

-- Teachers may register content only under their own account.
drop policy if exists "Teachers insert their own learning content" on public.learning_content;
create policy "Teachers insert their own learning content"
on public.learning_content
for insert
to authenticated
with check (
  public.current_user_role() = 'teacher'
  and created_by = auth.uid()
);

-- Teachers may edit only their own content.
drop policy if exists "Teachers update their own learning content" on public.learning_content;
create policy "Teachers update their own learning content"
on public.learning_content
for update
to authenticated
using (
  public.current_user_role() = 'teacher'
  and created_by = auth.uid()
)
with check (
  public.current_user_role() = 'teacher'
  and created_by = auth.uid()
);

-- Teachers may delete only their own content.
drop policy if exists "Teachers delete their own learning content" on public.learning_content;
create policy "Teachers delete their own learning content"
on public.learning_content
for delete
to authenticated
using (
  public.current_user_role() = 'teacher'
  and created_by = auth.uid()
);
