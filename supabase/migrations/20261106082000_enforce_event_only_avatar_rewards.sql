
create or replace function public.enforce_event_only_avatar_reward()
returns trigger language plpgsql security definer set search_path=public,pg_temp as $$
declare v_order integer;v_active boolean;
begin
 select display_order,is_active into v_order,v_active from public.avatar_characters where slug=new.character_slug;
 if not found or v_active is not true or v_order<=19 or new.character_slug='rkbot' then
   raise exception 'Limited-time events can only reward event-exclusive avatars outside the regular lootbox roster.';
 end if;
 return new;
end; $$;
revoke all on function public.enforce_event_only_avatar_reward() from public;
drop trigger if exists enforce_event_only_avatar_reward on public.limited_time_event_rewards;
create trigger enforce_event_only_avatar_reward before insert or update of character_slug on public.limited_time_event_rewards
for each row execute function public.enforce_event_only_avatar_reward();
