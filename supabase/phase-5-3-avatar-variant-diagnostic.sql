-- Mr. Matt's eLearning Portal 2.0
-- Phase 5.3: read-only live-schema diagnostic for the character variant foundation.
-- Run in Supabase SQL Editor. This returns ONE JSON row and makes no changes.
-- Required before creating the variant/profile migration: the architecture requires
-- preserving the live avatar schema, RLS, grants, and all existing ownership rows.

with target_tables(table_name) as (
  values
    ('avatar_characters'),
    ('avatar_skins'),
    ('student_unlocked_characters'),
    ('student_unlocked_skins'),
    ('student_avatar_profiles')
),
table_metadata as (
  select
    t.table_name,
    to_regclass('public.' || t.table_name) is not null as exists,
    coalesce((
      select jsonb_agg(jsonb_build_object(
        'column', c.column_name,
        'type', c.data_type,
        'udt', c.udt_name,
        'nullable', c.is_nullable,
        'default', c.column_default
      ) order by c.ordinal_position)
      from information_schema.columns c
      where c.table_schema='public' and c.table_name=t.table_name
    ), '[]'::jsonb) as columns,
    coalesce((
      select jsonb_agg(jsonb_build_object(
        'name', con.conname,
        'type', con.contype,
        'definition', pg_get_constraintdef(con.oid)
      ) order by con.conname)
      from pg_constraint con
      where con.conrelid=to_regclass('public.' || t.table_name)
    ), '[]'::jsonb) as constraints,
    coalesce((
      select jsonb_agg(jsonb_build_object(
        'name', p.policyname,
        'command', p.cmd,
        'roles', p.roles,
        'using', p.qual,
        'check', p.with_check
      ) order by p.policyname)
      from pg_policies p
      where p.schemaname='public' and p.tablename=t.table_name
    ), '[]'::jsonb) as policies,
    coalesce((
      select jsonb_agg(jsonb_build_object(
        'grantee', g.grantee,
        'privilege', g.privilege_type
      ) order by g.grantee, g.privilege_type)
      from information_schema.role_table_grants g
      where g.table_schema='public' and g.table_name=t.table_name
    ), '[]'::jsonb) as grants
  from target_tables t
),
character_catalogue as (
  select coalesce(jsonb_agg(jsonb_build_object(
    'slug', slug,
    'name', name,
    'asset_path', asset_path,
    'display_order', display_order,
    'is_default', is_default,
    'unlock_achievement_slug', unlock_achievement_slug,
    'is_active', is_active
  ) order by display_order, slug), '[]'::jsonb) as rows
  from public.avatar_characters
),
skin_catalogue as (
  select coalesce(jsonb_agg(jsonb_build_object(
    'slug', slug,
    'character_slug', character_slug,
    'tier', tier,
    'asset_path', asset_path,
    'unlock_achievement_slug', unlock_achievement_slug,
    'is_active', is_active
  ) order by character_slug, display_order, slug), '[]'::jsonb) as rows
  from public.avatar_skins
),
row_counts as (
  select jsonb_build_object(
    'avatar_characters', (select count(*) from public.avatar_characters),
    'avatar_skins', (select count(*) from public.avatar_skins),
    'student_unlocked_characters', (select count(*) from public.student_unlocked_characters),
    'student_unlocked_skins', (select count(*) from public.student_unlocked_skins),
    'student_avatar_profiles', (select count(*) from public.student_avatar_profiles)
  ) as counts
),
relevant_functions as (
  select coalesce(jsonb_agg(jsonb_build_object(
    'name', p.proname,
    'arguments', pg_get_function_identity_arguments(p.oid),
    'definition', pg_get_functiondef(p.oid)
  ) order by p.proname), '[]'::jsonb) as rows
  from pg_proc p
  join pg_namespace n on n.oid=p.pronamespace
  where n.nspname='public'
    and p.proname in ('set_my_avatar','grant_character_base_skin','sync_student_xp_avatar_rewards')
)
select jsonb_pretty(jsonb_build_object(
  'tables', (select jsonb_agg(to_jsonb(m) order by m.table_name) from table_metadata m),
  'character_catalogue', (select rows from character_catalogue),
  'skin_catalogue', (select rows from skin_catalogue),
  'row_counts', (select counts from row_counts),
  'relevant_functions', (select rows from relevant_functions)
)) as phase_5_3_diagnostic;
