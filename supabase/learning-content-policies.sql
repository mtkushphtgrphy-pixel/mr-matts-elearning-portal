-- Mr. Matt's eLearning Portal
-- Allow authenticated teachers to register their own learning content.
-- Run this in Supabase SQL Editor.

grant insert on table public.learning_content to authenticated;

alter table public.learning_content enable row level security;

drop policy if exists "Teachers insert their own learning content" on public.learning_content;

create policy "Teachers insert their own learning content"
on public.learning_content
for insert
to authenticated
with check (
  public.current_user_role() = 'teacher'
  and created_by = auth.uid()
);
