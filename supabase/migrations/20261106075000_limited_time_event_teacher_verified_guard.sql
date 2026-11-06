alter table public.limited_time_event_objectives
  add constraint limited_time_event_teacher_verified_requires_review
  check (objective_type <> 'teacher_verified' or verification_mode in ('teacher', 'both'));
