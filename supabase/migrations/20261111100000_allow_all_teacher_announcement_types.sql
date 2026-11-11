alter table public.announcements
  drop constraint if exists announcements_type_check;

alter table public.announcements
  add constraint announcements_type_check
  check (announcement_type = any (array[
    'general',
    'test',
    'quiz',
    'assignment',
    'essay',
    'deadline',
    'optional',
    'reminder'
  ]));
