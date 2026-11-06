-- Allow teachers to attach original transparent WEBP artwork to limited-event avatar frames.
alter table public.avatar_frames
  add column if not exists image_url text,
  add column if not exists event_id uuid references public.limited_time_events(id) on delete cascade;
drop policy if exists "Teachers insert avatar frames" on public.avatar_frames;
drop policy if exists "Teachers update avatar frames" on public.avatar_frames;
drop policy if exists "Teachers delete avatar frames" on public.avatar_frames;
create policy "Teachers insert avatar frames" on public.avatar_frames for insert to authenticated with check (public.is_portal_teacher());
create policy "Teachers update avatar frames" on public.avatar_frames for update to authenticated using (public.is_portal_teacher()) with check (public.is_portal_teacher());
create policy "Teachers delete avatar frames" on public.avatar_frames for delete to authenticated using (public.is_portal_teacher());

grant insert,update,delete on public.avatar_frames to authenticated;
