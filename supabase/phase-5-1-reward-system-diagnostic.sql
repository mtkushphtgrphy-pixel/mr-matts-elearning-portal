-- Phase 5.1 live reward-system diagnostic
-- READ-ONLY: safe to run in Supabase SQL Editor using a role that can inspect
-- public schema metadata. Returns definitions/metadata and aggregate counts only;
-- no student names, emails, individual XP totals, or ownership identities.
-- Does not modify tables, rows, functions, triggers, grants, or policies.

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
           'udt_name', c.udt_name,
           'nullable', c.is_nullable,
           'default', c.column_default
         ) order by c.ordinal_position) as columns
  from information_schema.columns c
  join target_tables t on t.table_name = c.table_name
  where c.table_schema = 'public'
  group by c.table_name
),
constraints_report as (
  select coalesce(jsonb_agg(jsonb_build_object(
    'table', tc.table_name,
    'name', tc.constraint_name,
    'type', tc.constraint_type,
    'definition', pg_get_constraintdef(pc.oid, true)
  ) order by tc.table_name, tc.constraint_name), '[]'::jsonb) as rows
  from information_schema.table_constraints tc
  join pg_constraint pc
    on pc.conname = tc.constraint_name
   and pc.conrelid = format('%I.%I', tc.constraint_schema, tc.table_name)::regclass
  join target_tables t on t.table_name = tc.table_name
  where tc.constraint_schema = 'public'
),
indexes_report as (
  select coalesce(jsonb_agg(jsonb_build_object(
    'table', tablename,
    'index', indexname,
    'definition', indexdef
  ) order by tablename, indexname), '[]'::jsonb) as rows
  from pg_indexes
  where schemaname = 'public'
    and tablename in (select table_name from target_tables)
),
rank_rules as (
  select coalesce(jsonb_agg(jsonb_build_object(
    'slug', slug,
    'name', name,
    'condition_type', condition_type,
    'threshold', threshold,
    'reward_skin_tier', reward_skin_tier,
    'grade_scope', grade_scope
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
    'roles', roles,
    'using', qual,
    'with_check', with_check
  ) order by tablename, policyname), '[]'::jsonb) as rows
  from pg_policies
  where schemaname = 'public'
    and tablename in (select table_name from target_tables)
),
trigger_report as (
  select coalesce(jsonb_agg(jsonb_build_object(
    'table', c.relname,
    'trigger', t.tgname,
    'enabled', t.tgenabled,
    'definition', pg_get_triggerdef(t.oid, true),
    'function', pn.nspname || '.' || p.proname
  ) order by c.relname, t.tgname), '[]'::jsonb) as rows
  from pg_trigger t
  join pg_class c on c.oid = t.tgrelid
  join pg_namespace n on n.oid = c.relnamespace
  join pg_proc p on p.oid = t.tgfoid
  join pg_namespace pn on pn.oid = p.pronamespace
  where not t.tgisinternal
    and n.nspname = 'public'
    and c.relname in (
      select table_name from target_tables
      union all select 'profiles'
    )
),
function_report as (
  select coalesce(jsonb_agg(jsonb_build_object(
    'signature', p.oid::regprocedure::text,
    'security_definer', p.prosecdef,
    'language', l.lanname,
    'definition', pg_get_functiondef(p.oid)
  ) order by p.proname, p.oid), '[]'::jsonb) as rows
  from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace
  join pg_language l on l.oid = p.prolang
  where n.nspname = 'public'
    and p.proname in (
      'refresh_student_rewards',
      'sync_student_xp_avatar_rewards',
      'trigger_sync_student_xp_avatar_rewards',
      'award_achievement_xp',
      '_apply_student_xp',
      'set_my_avatar',
      'grant_character_base_skin'
    )
),
grant_report as (
  select coalesce(jsonb_agg(jsonb_build_object(
    'table', table_name,
    'grantee', grantee,
    'privilege', privilege_type
  ) order by table_name, grantee, privilege_type), '[]'::jsonb) as rows
  from information_schema.role_table_grants
  where table_schema = 'public'
    and table_name in (select table_name from target_tables)
)
select jsonb_pretty(jsonb_build_object(
  'columns', coalesce((select jsonb_object_agg(table_name, columns) from columns_report), '{}'::jsonb),
  'constraints', (select rows from constraints_report),
  'indexes', (select rows from indexes_report),
  'rank_achievement_definitions', (select rows from rank_rules),
  'avatar_characters', (select rows from character_catalogue),
  'avatar_skins', (select rows from skin_catalogue),
  'aggregate_row_counts', (select counts from table_counts),
  'rls_policies', (select rows from policy_report),
  'triggers', (select rows from trigger_report),
  'reward_function_definitions', (select rows from function_report),
  'table_grants', (select rows from grant_report)
)) as phase_5_1_diagnostic;
