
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
  if tg_table_name = 'avatar_characters' then
    if old.event_id is not null
       or left(coalesce(old.slug,''),6) = 'event_'
       or coalesce(old.display_order,0) >= 100 then
      raise exception 'Exclusive avatars are permanent catalogue items and cannot be deleted. Set is_active=false to retire an avatar instead.';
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
      raise exception 'Exclusive avatar variants are permanent collection records and cannot be deleted. Retire the parent avatar instead.';
    end if;
    return old;
  end if;

  return old;
end;
$$;

drop trigger if exists prevent_exclusive_avatar_character_delete on public.avatar_characters;
create trigger prevent_exclusive_avatar_character_delete
before delete on public.avatar_characters
for each row execute function public.prevent_exclusive_avatar_deletion();

drop trigger if exists prevent_exclusive_avatar_variant_delete on public.avatar_character_variants;
create trigger prevent_exclusive_avatar_variant_delete
before delete on public.avatar_character_variants
for each row execute function public.prevent_exclusive_avatar_deletion();
