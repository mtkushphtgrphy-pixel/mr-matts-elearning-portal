-- Dedicated public-read, teacher-write storage for limited-time event avatar artwork.
-- Only PNG and WebP files up to 5 MiB are accepted by this bucket.
insert into storage.buckets (id,name,public,file_size_limit,allowed_mime_types)
values ('limited-event-art','limited-event-art',true,5242880,array['image/png','image/webp'])
on conflict (id) do update set public=true,file_size_limit=5242880,allowed_mime_types=array['image/png','image/webp'];

drop policy if exists "Teachers upload limited event artwork" on storage.objects;
create policy "Teachers upload limited event artwork"
on storage.objects for insert to authenticated
with check (bucket_id='limited-event-art' and public.is_portal_teacher());

drop policy if exists "Teachers update limited event artwork" on storage.objects;
create policy "Teachers update limited event artwork"
on storage.objects for update to authenticated
using (bucket_id='limited-event-art' and public.is_portal_teacher())
with check (bucket_id='limited-event-art' and public.is_portal_teacher());

drop policy if exists "Teachers delete limited event artwork" on storage.objects;
create policy "Teachers delete limited event artwork"
on storage.objects for delete to authenticated
using (bucket_id='limited-event-art' and public.is_portal_teacher());

drop policy if exists "Limited event artwork is publicly readable" on storage.objects;
create policy "Limited event artwork is publicly readable"
on storage.objects for select to public
using (bucket_id='limited-event-art');
