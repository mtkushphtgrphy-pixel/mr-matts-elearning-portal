create table if not exists public.student_notification_reads (
  student_id uuid not null references auth.users(id) on delete cascade,
  notification_key text not null,
  read_at timestamptz not null default now(),
  created_at timestamptz not null default now(),
  primary key (student_id, notification_key)
);

alter table public.student_notification_reads enable row level security;

drop policy if exists "Students can view their own notification reads" on public.student_notification_reads;
create policy "Students can view their own notification reads"
  on public.student_notification_reads for select
  to authenticated
  using ((select auth.uid()) = student_id);

drop policy if exists "Students can record their own notification reads" on public.student_notification_reads;
create policy "Students can record their own notification reads"
  on public.student_notification_reads for insert
  to authenticated
  with check ((select auth.uid()) = student_id);

drop policy if exists "Students can update their own notification reads" on public.student_notification_reads;
create policy "Students can update their own notification reads"
  on public.student_notification_reads for update
  to authenticated
  using ((select auth.uid()) = student_id)
  with check ((select auth.uid()) = student_id);

grant select, insert, update on public.student_notification_reads to authenticated;