-- Align teacher event publishing with the eight-level free/paid Battle Pass.
alter table public.avatar_characters
  add column if not exists event_id uuid references public.limited_time_events(id) on delete set null;
create unique index if not exists avatar_characters_event_id_unique
  on public.avatar_characters(event_id) where event_id is not null;

create or replace function public.save_limited_event_avatar(
  p_event_id uuid,p_name text,p_description text,p_male_asset_url text,p_female_asset_url text
) returns text language plpgsql security definer set search_path=public,pg_temp as $function$
declare v_slug text:='event_'||replace(p_event_id::text,'-','');v_order integer;
begin
 if not public.is_portal_teacher() then raise exception 'Teacher permission required'; end if;
 if not exists(select 1 from public.limited_time_events where id=p_event_id) then raise exception 'Event not found'; end if;
 if length(trim(coalesce(p_name,'')))<2 or length(trim(p_name))>100 then raise exception 'Avatar name must be between 2 and 100 characters'; end if;
 if coalesce(p_male_asset_url,'') !~* '^https?://' or coalesce(p_female_asset_url,'') !~* '^https?://' then raise exception 'Upload both male and female avatar artwork first'; end if;
 select greatest(100,coalesce(max(display_order),99)+1) into v_order from public.avatar_characters where event_id is null or event_id<>p_event_id;
 insert into public.avatar_characters(slug,name,description,asset_path,is_default,display_order,is_active,unlock_achievement_slug,event_id)
 values(v_slug,trim(p_name),left(coalesce(p_description,''),1000),trim(p_male_asset_url),false,v_order,true,null,p_event_id)
 on conflict(slug) do update set name=excluded.name,description=excluded.description,asset_path=excluded.asset_path,is_active=true,event_id=p_event_id;
 insert into public.avatar_character_variants(slug,character_slug,variant_code,display_name,description,asset_path,display_order,is_active)
 values
  (v_slug||'_male',v_slug,'male',trim(p_name)||' — Male',left(coalesce(p_description,''),1000),trim(p_male_asset_url),1,true),
  (v_slug||'_female',v_slug,'female',trim(p_name)||' — Female',left(coalesce(p_description,''),1000),trim(p_female_asset_url),2,true)
 on conflict(slug) do update set character_slug=excluded.character_slug,variant_code=excluded.variant_code,display_name=excluded.display_name,description=excluded.description,asset_path=excluded.asset_path,is_active=true;
 return v_slug;
end;$function$;
revoke all on function public.save_limited_event_avatar(uuid,text,text,text,text) from public,anon;
grant execute on function public.save_limited_event_avatar(uuid,text,text,text,text) to authenticated;

create or replace function public.require_five_missions_before_event_publish()
returns trigger language plpgsql security definer set search_path=public,pg_temp as $function$
declare v_mission_count integer;v_avatar_count integer;v_pass_count integer;v_free_count integer;v_paid_count integer;
begin
 if new.status='published' and old.status is distinct from 'published' then
  select count(*) into v_mission_count from public.limited_time_event_objectives where event_id=new.id and is_battle_pass_mission=true;
  select count(*) into v_avatar_count from public.limited_time_event_rewards r join public.avatar_characters c on c.slug=r.character_slug where r.event_id=new.id and c.event_id=new.id;
  select count(*) into v_pass_count from public.limited_time_event_pass_rewards where event_id=new.id and pass_track in ('free','paid');
  select count(*) into v_free_count from public.limited_time_event_pass_rewards where event_id=new.id and pass_track='free';
  select count(*) into v_paid_count from public.limited_time_event_pass_rewards where event_id=new.id and pass_track='paid';
  if v_mission_count<>5 then raise exception 'Approve exactly five missions before publishing this event (currently %).',v_mission_count; end if;
  if v_avatar_count<>1 then raise exception 'Upload and save the event-exclusive avatar artwork before publishing.'; end if;
  if v_pass_count<>16 or v_free_count<>8 or v_paid_count<>8 then raise exception 'Configure all 8 levels on both Battle Pass tracks (free: %, paid: %).',v_free_count,v_paid_count; end if;
  if jsonb_typeof(coalesce(new.theme_config,'{}'::jsonb))<>'object' then raise exception 'Event theme configuration must be a JSON object.'; end if;
 end if;
 return new;
end;$function$;
