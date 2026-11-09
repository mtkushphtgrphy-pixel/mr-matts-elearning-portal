-- Allow exclusive avatar deletion only inside the authenticated event-deletion RPC.
create or replace function public.prevent_exclusive_avatar_deletion()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  parent_event_id uuid;
  parent_display_order integer;
  parent_slug text;
begin
  if current_setting('app.allow_exclusive_avatar_delete', true) = 'on' then
    return old;
  end if;

  if tg_table_name = 'avatar_characters' then
    if old.event_id is not null
       or left(coalesce(old.slug,''),6) = 'event_'
       or coalesce(old.display_order,0) >= 100 then
      raise exception 'Exclusive avatars can only be removed when their event is permanently deleted.';
    end if;
    return old;
  end if;

  if tg_table_name = 'avatar_character_variants' then
    select event_id, display_order, slug
      into parent_event_id, parent_display_order, parent_slug
      from public.avatar_characters
      where slug = old.character_slug;

    if parent_event_id is not null
       or coalesce(parent_display_order,0) >= 100
       or left(coalesce(parent_slug,old.character_slug,''),6) = 'event_'
       or left(coalesce(old.character_slug,''),6) = 'event_' then
      raise exception 'Exclusive avatar variants can only be removed when their event is permanently deleted.';
    end if;
    return old;
  end if;
  return old;
end;
$$;

create or replace function public.delete_limited_time_event(p_event_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_role text;
  v_title text;
begin
  if auth.uid() is null then
    raise exception 'Authentication required.';
  end if;
  select role into v_role from public.profiles where id = auth.uid();
  if v_role is distinct from 'teacher' then
    raise exception 'Teacher access required.';
  end if;

  select title into v_title from public.limited_time_events where id = p_event_id for update;
  if not found then
    raise exception 'Event not found.';
  end if;

  perform set_config('app.allow_exclusive_avatar_delete','on',true);

  -- Remove event reward references before deleting the event-owned avatar.
  delete from public.limited_time_event_rewards where event_id = p_event_id;

  -- Event-owned exclusive avatars and their variants are deleted as part of this transaction.
  -- Foreign-key protections intentionally stop deletion if a student has a retained claim/ownership record.
  delete from public.avatar_characters where event_id = p_event_id;

  delete from public.limited_time_events where id = p_event_id;
  return jsonb_build_object('success',true,'title',v_title);
end;
$$;

revoke all on function public.delete_limited_time_event(uuid) from public, anon;
grant execute on function public.delete_limited_time_event(uuid) to authenticated;

-- Retire the three confirmed test avatars from the selectable catalogue for both variants.
-- Keep their rows for historical references; they cannot be selected or newly awarded.
update public.avatar_characters
set is_active = false
where lower(name) in ('oumterk','oumtuk','apsara');

update public.avatar_character_variants
set is_active = false
where character_slug in (
  select slug from public.avatar_characters
  where lower(name) in ('oumterk','oumtuk','apsara')
);
