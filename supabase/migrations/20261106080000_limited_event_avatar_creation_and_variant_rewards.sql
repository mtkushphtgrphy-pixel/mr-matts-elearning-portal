
create or replace function public.grant_limited_event_rewards(p_event_id uuid,p_student_id uuid)
returns integer language plpgsql security definer set search_path=public,pg_temp as $$
declare v_claimed integer:=0;
begin
 if not exists(select 1 from public.limited_time_events e join public.profiles p on p.id=p_student_id where e.id=p_event_id and e.status='published' and now() between e.starts_at and e.ends_at and p.role='student' and (e.grade_scope='shared' or e.grade_scope=p.grade::text)) then return 0; end if;
 if exists(select 1 from public.limited_time_event_objectives o left join public.student_event_progress sp on sp.event_id=o.event_id and sp.objective_id=o.id and sp.student_id=p_student_id where o.event_id=p_event_id and ((o.verification_mode in('automatic','both') and coalesce(sp.current_value,0)<o.target) or (o.verification_mode in('teacher','both') and coalesce(sp.verified_value,0)<o.target))) then return 0; end if;
 with inserted as (
  insert into public.student_event_reward_claims(event_id,student_id,character_slug)
  select r.event_id,p_student_id,r.character_slug from public.limited_time_event_rewards r
  where r.event_id=p_event_id on conflict(event_id,student_id,character_slug) do nothing returning character_slug
 ), unlocks as (
  insert into public.student_unlocked_characters(student_id,character_slug,source_achievement_slug)
  select p_student_id,i.character_slug,'limited_event:'||p_event_id::text from inserted i
  where not exists(select 1 from public.student_unlocked_characters u where u.student_id=p_student_id and u.character_slug=i.character_slug)
  returning 1
 ), variant_unlocks as (
  insert into public.student_unlocked_character_variants(student_id,variant_slug,source)
  select p_student_id,v.slug,'limited_event' from inserted i
  join public.avatar_character_variants v on v.character_slug=i.character_slug and v.is_active=true
  on conflict do nothing returning 1
 ) select count(*) into v_claimed from inserted;
 return v_claimed;
end; $$;

create or replace function public.create_limited_event_avatar(
 p_name text,p_slug text,p_description text,p_male_asset_url text,p_female_asset_url text
) returns text language plpgsql security definer set search_path=public,pg_temp as $$
declare v_slug text;v_order integer;
begin
 if not public.is_portal_teacher() then raise exception 'Teacher permission required'; end if;
 v_slug:=lower(trim(coalesce(p_slug,'')));
 if v_slug='' then v_slug:=trim(both '_' from regexp_replace(lower(trim(coalesce(p_name,''))),'[^a-z0-9]+','_','g')); end if;
 if length(v_slug)<3 or length(v_slug)>70 or v_slug !~ '^[a-z0-9]+(_[a-z0-9]+)*$' then raise exception 'Use a valid avatar slug (letters, numbers and underscores).'; end if;
 if length(trim(coalesce(p_name,'')))<2 or length(trim(p_name))>100 then raise exception 'Avatar name must be between 2 and 100 characters.'; end if;
 if coalesce(p_male_asset_url,'') !~* '^https?://' or coalesce(p_female_asset_url,'') !~* '^https?://' then raise exception 'Provide direct HTTPS or HTTP image URLs for both avatar variants.'; end if;
 if exists(select 1 from public.avatar_characters where slug=v_slug) then raise exception 'That avatar slug already exists.'; end if;
 select greatest(100,coalesce(max(display_order),99)+1) into v_order from public.avatar_characters;
 insert into public.avatar_characters(slug,name,description,asset_path,is_default,display_order,is_active,unlock_achievement_slug)
 values(v_slug,trim(p_name),left(coalesce(p_description,''),1000),trim(p_male_asset_url),false,v_order,true,null);
 insert into public.avatar_character_variants(slug,character_slug,variant_code,display_name,description,asset_path,display_order,is_active)
 values
 (v_slug||'_male',v_slug,'male',trim(p_name)||' — Male',left(coalesce(p_description,''),1000),trim(p_male_asset_url),1,true),
 (v_slug||'_female',v_slug,'female',trim(p_name)||' — Female',left(coalesce(p_description,''),1000),trim(p_female_asset_url),2,true);
 return v_slug;
end; $$;
revoke all on function public.create_limited_event_avatar(text,text,text,text,text) from public;
grant execute on function public.create_limited_event_avatar(text,text,text,text,text) to authenticated;
