-- Allow teachers to publish external resource links without uploading a file.
-- Existing file-backed resources remain unchanged.
alter table public.resources
  add column if not exists external_url text;

do $$
begin
  if not exists (
    select 1
    from pg_constraint
    where conname = 'resources_external_url_http_check'
      and conrelid = 'public.resources'::regclass
  ) then
    alter table public.resources
      add constraint resources_external_url_http_check
      check (
        external_url is null
        or external_url ~* '^https?://'
      );
  end if;
end
$$;
