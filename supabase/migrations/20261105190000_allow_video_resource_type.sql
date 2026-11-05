-- Allow MP4 resources to be saved with resource_type = 'video'.
-- Keep the portal's existing resource categories, including legacy worksheet rows.

alter table public.resources
  drop constraint if exists resources_resource_type_check;

alter table public.resources
  add constraint resources_resource_type_check
  check (
    resource_type in (
      'presentation',
      'video',
      'quiz',
      'notes',
      'other',
      'worksheet'
    )
  );
