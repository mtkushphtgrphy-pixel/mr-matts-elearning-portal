-- Phase 5.1 live-schema diagnostic (read-only; safe to run in Supabase SQL Editor)
-- Returns schema metadata and aggregate counts only. No student names, emails, or individual XP totals.
with target_tables(table_name) as (
  values
    ('achievement_definitions'),
    ('student_achievements'),
    ('avatar_characters'),
    ('avatar_skins'),
    ('student_unlocked_characters'),
    ('student_unlocked_skins'),
    ('student_xp_accounts'),
    ('student_avatar_profiles')
),
columns_report as (
  select c.table_name,
         jsonb_agg(jsonb_build_object(
           'column', c.column_name,
           'type', c.data_type,
           'nullable', c.is_nullable,
           'default', c.column_default
         ) order by c.ordinal_position) as columns
  from information_schema.columns c
  join target_tables t on t.table_name = c.table_name
  where c.table_schema = 'public'
  group by c.table_name
),
rank_rules as (
  select coalesce(jsonb_agg(jsonb_build_object(
    'slug', slug,
    'name', name,
    'condition_type', condition_type,
    'threshold', threshold,
    'reward_skin_tier', reward_skin_tier
  ) order by threshold, slug), '[]'::jsonb) as rows
  from public.achievement_definitions
  where slug like 'xp_rank_%'
),
skin_catalogue as (
  select coalesce(jsonb_agg(jsonb_build_object(
    'slug', slug,
    'character_slug', character_slug,
    'tier', tier,
    'unlock_achievement_slug', unlock_achievement_slug,
    'active', is_active
  ) order by character_slug, display_order, slug), '[]'::jsonb) as rows
  from public.avatar_skins
),
character_catalogue as (
  select coalesce(jsonb_agg(jsonb_build_object(
    'slug', slug,
    'name', name,
    'active', is_active,
    'default', is_default,
    'unlock_achievement_slug', unlock_achievement_slug
  ) order by display_order, slug), '[]'::jsonb) as rows
  from public.avatar_characters
),
table_counts as (
  select jsonb_object_agg(table_name, row_count) as counts
  from (
    select 'student_achievements' as table_name, count(*) as row_count from public.student_achievements
    union all select 'student_unlocked_characters', count(*) from public.student_unlocked_characters
    union all select 'student_unlocked_skins', count(*) from public.student_unlocked_skins
    union all select 'student_xp_accounts', count(*) from public.student_xp_accounts
    union all select 'student_avatar_profiles', count(*) from public.student_avatar_profiles
  ) x
),
policy_report as (
  select coalesce(jsonb_agg(jsonb_build_object(
    'table', tablename,
    'policy', policyname,
    'command', cmd,
    'roles', roles
  ) order by tablename, policyname), '[]'::jsonb) as rows
  from pg_policies
  where schemaname = 'public'
    and tablename in (
      'achievement_definitions','student_achievements','avatar_characters',
      'avatar_skins','student_unlocked_characters','student_unlocked_skins',
      'student_xp_accounts','student_avatar_profiles'
    )
)
select jsonb_pretty(jsonb_build_object(
  'columns', coalesce((select jsonb_object_agg(table_name, columns) from columns_report), '{}'::jsonb),
  'rank_achievement_definitions', (select rows from rank_rules),
  'avatar_characters', (select rows from character_catalogue),
  'avatar_skins', (select rows from skin_catalogue),
  'aggregate_row_counts', (select counts from table_counts),
  'rls_policies', (select rows from policy_report)
)) as phase_5_1_diagnostic;
