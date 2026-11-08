-- Allow authenticated teacher accounts to upload learning resources
-- only into their own UUID-prefixed folder in the private learning-materials bucket.
-- The teacher upload code stores files at: <auth.uid()>/<timestamp>-<filename>

drop policy if exists "Teachers upload their own learning materials" on storage.objects;

create policy "Teachers upload their own learning materials"
on storage.objects
for insert
to authenticated
with check (
  bucket_id = 'learning-materials'
  and public.current_user_role() = 'teacher'
  and (storage.foldername(name))[1] = auth.uid()::text
);
