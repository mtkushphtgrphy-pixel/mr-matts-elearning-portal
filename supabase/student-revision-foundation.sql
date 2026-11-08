-- Mr. Matt's eLearning Portal 2.0
-- Phase 1: Student Revision, Exam Simulation & Achievement Database Foundation
-- Additive migration: does not drop or alter existing quiz tables/RPCs.
-- Run once in Supabase SQL Editor using the project owner role.

begin;

-- ============================================================
-- 1. STUDY-GUIDE EXPLANATIONS
-- AI-generated explanations are stored against quiz questions and
-- linked to the uploaded unit study-guide resource. Students only
-- see explanations after teacher approval and for their own grade.
-- ============================================================

create table if not exists public.question_explanations (
  id uuid primary key default gen_random_uuid(),
  question_id uuid not null references public.quiz_questions(id) on delete cascade,
  source_resource_id uuid,
  grade smallint not null check (grade in (9, 11)),
  subject text not null,
  topic text,
  explanation text not null,
  source_excerpt text,
  approval_status text not null default 'pending'
    check (approval_status in ('pending', 'approved', 'rejected')),
  generated_by uuid references auth.users(id) on delete set null,
  reviewed_by uuid references auth.users(id) on delete set null,
  reviewed_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (question_id, source_resource_id)
);

create index if not exists question_explanations_grade_status_idx
  on public.question_explanations (grade, approval_status);


-- ============================================================
-- 2. MY MISTAKES NOTEBOOK
-- One durable notebook entry per student/question. Repeated wrong
-- answers increment occurrence_count. Answer snapshots are written
-- by a trusted server-side quiz submission workflow in Phase 2.
-- Students may read their own entries and change understood_at only.
-- ============================================================

create table if not exists public.student_mistakes (
  id uuid primary key default gen_random_uuid(),
  student_id uuid not null references public.profiles(id) on delete cascade,
  quiz_id uuid not null references public.quizzes(id) on delete cascade,
  question_id uuid not null references public.quiz_questions(id) on delete cascade,
  first_attempt_id uuid references public.quiz_attempts(id) on delete set null,
  latest_attempt_id uuid references public.quiz_attempts(id) on delete set null,
  question_prompt text not null,
  question_type text,
  question_options jsonb,
  topic text,
  student_answer text,
  correct_answer text,
  explanation text,
  occurrence_count integer not null default 1 check (occurrence_count > 0),
  first_missed_at timestamptz not null default now(),
  last_missed_at timestamptz not null default now(),
  understood_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (student_id, question_id)
);

create index if not exists student_mistakes_student_recent_idx
  on public.student_mistakes (student_id, last_missed_at desc);

create index if not exists student_mistakes_student_topic_idx
  on public.student_mistakes (student_id, topic);


-- ============================================================
-- 3. TOPIC MASTERY
-- Server-maintained aggregates. Mastery is calculated from submitted
-- answers, not from student-entered percentages.
-- ============================================================

create table if not exists public.student_topic_mastery (
  id uuid primary key default gen_random_uuid(),
  student_id uuid not null references public.profiles(id) on delete cascade,
  grade smallint not null check (grade in (9, 11)),
  subject text not null,
  topic text not null,
  questions_attempted integer not null default 0 check (questions_attempted >= 0),
  questions_correct integer not null default 0 check (questions_correct >= 0),
  mastery_percent numeric(5,2) not null default 0
    check (mastery_percent >= 0 and mastery_percent <= 100),
  last_practised_at timestamptz,
  mastered_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (student_id, subject, topic),
  check (questions_correct <= questions_attempted)
);

create index if not exists student_topic_mastery_student_idx
  on public.student_topic_mastery (student_id, grade, subject);


-- ============================================================
-- 4. EXAM SIMULATION ATTEMPTS
-- Grade 9 = IGCSE Biology; Grade 11 = IB Chemistry.
-- The tables hold exam settings, a frozen question set, and responses.
-- Answer-key grading remains server-side and is added in Phase 2.
-- ============================================================

create table if not exists public.exam_attempts (
  id uuid primary key default gen_random_uuid(),
  student_id uuid not null references public.profiles(id) on delete cascade,
  grade smallint not null check (grade in (9, 11)),
  exam_style text not null check (
    (grade = 9 and exam_style = 'IGCSE') or
    (grade = 11 and exam_style = 'IB')
  ),
  subject text not null,
  title text not null default 'Practice examination',
  question_count integer not null check (question_count between 1 and 200),
  duration_seconds integer check (duration_seconds is null or duration_seconds between 60 and 14400),
  selected_topics jsonb not null default '[]'::jsonb
    check (jsonb_typeof(selected_topics) = 'array'),
  difficulty text not null default 'mixed'
    check (difficulty in ('mixed', 'easy', 'standard', 'challenging')),
  status text not null default 'in_progress'
    check (status in ('in_progress', 'submitted', 'graded', 'abandoned')),
  score numeric(8,2),
  max_score numeric(8,2),
  started_at timestamptz not null default now(),
  submitted_at timestamptz,
  graded_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (score is null or score >= 0),
  check (max_score is null or max_score >= 0),
  check (score is null or max_score is null or score <= max_score)
);

create index if not exists exam_attempts_student_recent_idx
  on public.exam_attempts (student_id, started_at desc);

create table if not exists public.exam_attempt_questions (
  id uuid primary key default gen_random_uuid(),
  exam_attempt_id uuid not null references public.exam_attempts(id) on delete cascade,
  question_id uuid not null references public.quiz_questions(id) on delete restrict,
  position integer not null check (position > 0),
  marks numeric(6,2) not null default 1 check (marks > 0),
  question_snapshot jsonb not null,
  created_at timestamptz not null default now(),
  unique (exam_attempt_id, position),
  unique (exam_attempt_id, question_id)
);

create table if not exists public.exam_attempt_responses (
  id uuid primary key default gen_random_uuid(),
  exam_attempt_question_id uuid not null references public.exam_attempt_questions(id) on delete cascade,
  student_answer text,
  answered_at timestamptz,
  updated_at timestamptz not null default now(),
  unique (exam_attempt_question_id)
);

-- Detailed grading is deliberately separated from student-readable
-- responses so correct answers/marking data cannot leak during an exam.
create table if not exists public.exam_response_grading (
  id uuid primary key default gen_random_uuid(),
  exam_attempt_question_id uuid not null unique
    references public.exam_attempt_questions(id) on delete cascade,
  is_correct boolean,
  marks_awarded numeric(6,2),
  feedback text,
  correct_answer_snapshot text,
  graded_at timestamptz not null default now()
);


-- ============================================================
-- 5. ACHIEVEMENTS
-- Definitions are platform-controlled; student award/progress rows
-- are written by trusted server-side award logic in Phase 2.
-- ============================================================

create table if not exists public.achievement_definitions (
  slug text primary key,
  name text not null,
  description text not null,
  category text not null check (
    category in ('revision', 'mastery', 'exam', 'consistency', 'collection')
  ),
  difficulty text not null default 'easy'
    check (difficulty in ('easy', 'medium', 'hard', 'legendary')),
  condition_type text not null,
  threshold integer not null check (threshold > 0),
  reward_skin_tier text check (
    reward_skin_tier is null or reward_skin_tier in ('bronze', 'silver', 'gold', 'diamond', 'special')
  ),
  grade_scope text not null default 'shared'
    check (grade_scope in ('shared', '9', '11')),
  created_at timestamptz not null default now()
);

create table if not exists public.student_achievements (
  id uuid primary key default gen_random_uuid(),
  student_id uuid not null references public.profiles(id) on delete cascade,
  achievement_slug text not null references public.achievement_definitions(slug) on delete restrict,
  progress integer not null default 0 check (progress >= 0),
  unlocked_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (student_id, achievement_slug)
);

create index if not exists student_achievements_student_idx
  on public.student_achievements (student_id, unlocked_at desc);


-- ============================================================
-- 6. PG CHARACTER + COSMETIC CATALOGUE
-- Original friendly classroom characters. Artwork paths are nullable
-- until the final character/skin artwork is created and uploaded.
-- ============================================================

create table if not exists public.avatar_characters (
  slug text primary key,
  name text not null,
  description text not null,
  asset_path text,
  unlock_achievement_slug text references public.achievement_definitions(slug) on delete set null,
  is_default boolean not null default false,
  display_order integer not null default 0,
  is_active boolean not null default true,
  created_at timestamptz not null default now()
);

create table if not exists public.avatar_skins (
  slug text primary key,
  character_slug text not null references public.avatar_characters(slug) on delete cascade,
  name text not null,
  tier text not null check (tier in ('base', 'bronze', 'silver', 'gold', 'diamond', 'special')),
  description text not null default '',
  asset_path text,
  unlock_achievement_slug text references public.achievement_definitions(slug) on delete set null,
  display_order integer not null default 0,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  unique (character_slug, tier)
);

create table if not exists public.student_unlocked_characters (
  id uuid primary key default gen_random_uuid(),
  student_id uuid not null references public.profiles(id) on delete cascade,
  character_slug text not null references public.avatar_characters(slug) on delete restrict,
  unlocked_at timestamptz not null default now(),
  source_achievement_slug text references public.achievement_definitions(slug) on delete set null,
  unique (student_id, character_slug)
);

create table if not exists public.student_unlocked_skins (
  id uuid primary key default gen_random_uuid(),
  student_id uuid not null references public.profiles(id) on delete cascade,
  skin_slug text not null references public.avatar_skins(slug) on delete restrict,
  unlocked_at timestamptz not null default now(),
  source_achievement_slug text references public.achievement_definitions(slug) on delete set null,
  unique (student_id, skin_slug)
);

create table if not exists public.student_avatar_profiles (
  student_id uuid primary key references public.profiles(id) on delete cascade,
  selected_character_slug text not null references public.avatar_characters(slug) on delete restrict,
  selected_skin_slug text not null references public.avatar_skins(slug) on delete restrict,
  updated_at timestamptz not null default now()
);


-- ============================================================
-- 7. SEED ACHIEVEMENTS AND COSMETIC REWARDS
-- Tier progression: 3 / 7 / 15 / 30 distinct revision activities.
-- Character unlocks are separate from skin tiers.
-- ============================================================

insert into public.achievement_definitions
  (slug, name, description, category, difficulty, condition_type, threshold, reward_skin_tier)
values
  ('revision_bronze_3', 'First Steps', 'Complete 3 revision activities.', 'revision', 'easy', 'revision_activities', 3, 'bronze'),
  ('revision_silver_7', 'Getting Serious', 'Complete 7 revision activities.', 'revision', 'easy', 'revision_activities', 7, 'silver'),
  ('revision_gold_15', 'Dedicated Learner', 'Complete 15 revision activities.', 'revision', 'medium', 'revision_activities', 15, 'gold'),
  ('revision_diamond_30', 'Revision Champion', 'Complete 30 revision activities.', 'revision', 'hard', 'revision_activities', 30, 'diamond'),
  ('mastery_topics_5', 'Knowledge Seeker', 'Master 5 different topics.', 'mastery', 'medium', 'mastered_topics', 5, 'special'),
  ('exam_simulations_5', 'Exam Warrior', 'Complete 5 exam simulations.', 'exam', 'medium', 'exam_simulations', 5, 'special'),
  ('perfect_exam_1', 'Perfect Performance', 'Earn full marks in an exam simulation.', 'exam', 'hard', 'perfect_exams', 1, 'special'),
  ('streak_14', 'Consistency Champion', 'Maintain a 14-day learning streak.', 'consistency', 'hard', 'streak_days', 14, 'special'),
  ('unlock_scientist', 'Curious Mind', 'Complete 7 revision activities to unlock The Scientist.', 'collection', 'easy', 'revision_activities', 7, null),
  ('unlock_guardian', 'Exam Protector', 'Complete 5 exam simulations to unlock The Guardian.', 'collection', 'medium', 'exam_simulations', 5, null),
  ('unlock_enchanter', 'Topic Alchemist', 'Master 5 topics to unlock The Enchanter.', 'collection', 'medium', 'mastered_topics', 5, null)
on conflict (slug) do update set
  name = excluded.name,
  description = excluded.description,
  category = excluded.category,
  difficulty = excluded.difficulty,
  condition_type = excluded.condition_type,
  threshold = excluded.threshold,
  reward_skin_tier = excluded.reward_skin_tier;

insert into public.avatar_characters
  (slug, name, description, unlock_achievement_slug, is_default, display_order)
values
  ('explorer', 'The Explorer', 'A curious adventurer ready to discover new ideas.', null, true, 1),
  ('scientist', 'The Scientist', 'A thoughtful inventor who loves asking questions.', 'unlock_scientist', false, 2),
  ('guardian', 'The Guardian', 'A brave, helpful protector of knowledge.', 'unlock_guardian', false, 3),
  ('enchanter', 'The Enchanter', 'A creative problem-solver with a spark of imagination.', 'unlock_enchanter', false, 4)
on conflict (slug) do update set
  name = excluded.name,
  description = excluded.description,
  unlock_achievement_slug = excluded.unlock_achievement_slug,
  is_default = excluded.is_default,
  display_order = excluded.display_order,
  is_active = true;

insert into public.avatar_skins
  (slug, character_slug, name, tier, description, unlock_achievement_slug, display_order)
select
  c.slug || '_base',
  c.slug,
  'Everyday Outfit',
  'base',
  'The character’s original classroom-friendly outfit.',
  null,
  0
from public.avatar_characters c
on conflict (slug) do update set
  character_slug = excluded.character_slug,
  name = excluded.name,
  tier = excluded.tier,
  description = excluded.description,
  unlock_achievement_slug = excluded.unlock_achievement_slug,
  display_order = excluded.display_order,
  is_active = true;

insert into public.avatar_skins
  (slug, character_slug, name, tier, description, unlock_achievement_slug, display_order)
select
  c.slug || '_' || t.tier,
  c.slug,
  t.skin_name,
  t.tier,
  t.skin_description,
  t.achievement_slug,
  t.display_order
from public.avatar_characters c
cross join (values
  ('bronze', 'Bronze Outfit', 'A warm bronze-accented outfit earned through revision.', 'revision_bronze_3', 1),
  ('silver', 'Silver Outfit', 'A polished silver-accented outfit earned through revision.', 'revision_silver_7', 2),
  ('gold', 'Gold Outfit', 'A premium gold-accented outfit earned through revision.', 'revision_gold_15', 3),
  ('diamond', 'Diamond Outfit', 'A special diamond-accented outfit earned through revision.', 'revision_diamond_30', 4)
) as t(tier, skin_name, skin_description, achievement_slug, display_order)
on conflict (slug) do update set
  character_slug = excluded.character_slug,
  name = excluded.name,
  tier = excluded.tier,
  description = excluded.description,
  unlock_achievement_slug = excluded.unlock_achievement_slug,
  display_order = excluded.display_order,
  is_active = true;


-- ============================================================
-- 8. NEW STUDENT DEFAULT CHARACTER
-- Existing student profiles are backfilled; future student profiles
-- are initialized by a trigger. Existing profile data is untouched.
-- ============================================================

insert into public.student_unlocked_characters (student_id, character_slug)
select p.id, 'explorer'
from public.profiles p
where p.role::text = 'student'
on conflict (student_id, character_slug) do nothing;

insert into public.student_unlocked_skins (student_id, skin_slug)
select p.id, 'explorer_base'
from public.profiles p
where p.role::text = 'student'
on conflict (student_id, skin_slug) do nothing;

insert into public.student_avatar_profiles (student_id, selected_character_slug, selected_skin_slug)
select p.id, 'explorer', 'explorer_base'
from public.profiles p
where p.role::text = 'student'
on conflict (student_id) do nothing;

create or replace function public.initialize_student_avatar_profile()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if new.role::text = 'student' then
    insert into public.student_unlocked_characters (student_id, character_slug)
    values (new.id, 'explorer')
    on conflict (student_id, character_slug) do nothing;

    insert into public.student_unlocked_skins (student_id, skin_slug)
    values (new.id, 'explorer_base')
    on conflict (student_id, skin_slug) do nothing;

    insert into public.student_avatar_profiles (student_id, selected_character_slug, selected_skin_slug)
    values (new.id, 'explorer', 'explorer_base')
    on conflict (student_id) do nothing;
  end if;
  return new;
end;
$$;

drop trigger if exists initialize_student_avatar_profile on public.profiles;
create trigger initialize_student_avatar_profile
after insert on public.profiles
for each row execute function public.initialize_student_avatar_profile();


-- ============================================================
-- 9. ROW LEVEL SECURITY
-- Student-owned data is private to its owner. Catalogs are readable
-- by signed-in users. Trusted server-side RPCs will write protected
-- records in Phase 2; clients cannot self-award achievements or skins.
-- ============================================================

alter table public.question_explanations enable row level security;
alter table public.student_mistakes enable row level security;
alter table public.student_topic_mastery enable row level security;
alter table public.exam_attempts enable row level security;
alter table public.exam_attempt_questions enable row level security;
alter table public.exam_attempt_responses enable row level security;
alter table public.exam_response_grading enable row level security;
alter table public.achievement_definitions enable row level security;
alter table public.student_achievements enable row level security;
alter table public.avatar_characters enable row level security;
alter table public.avatar_skins enable row level security;
alter table public.student_unlocked_characters enable row level security;
alter table public.student_unlocked_skins enable row level security;
alter table public.student_avatar_profiles enable row level security;

-- Grants
grant select, insert, update, delete on public.question_explanations to authenticated;
grant select on public.student_mistakes to authenticated;
grant update (understood_at, updated_at) on public.student_mistakes to authenticated;
grant select on public.student_topic_mastery to authenticated;
grant select on public.exam_attempts to authenticated;
grant select on public.exam_attempt_questions to authenticated;
grant select on public.exam_attempt_responses to authenticated;
grant select on public.achievement_definitions to authenticated;
grant select on public.student_achievements to authenticated;
grant select on public.avatar_characters to authenticated;
grant select on public.avatar_skins to authenticated;
grant select on public.student_unlocked_characters to authenticated;
grant select on public.student_unlocked_skins to authenticated;
grant select on public.student_avatar_profiles to authenticated;

-- Approved explanations for the signed-in student's grade.
drop policy if exists "Students read approved explanations for their grade" on public.question_explanations;
create policy "Students read approved explanations for their grade"
on public.question_explanations for select to authenticated
using (
  approval_status = 'approved'
  and exists (
    select 1 from public.profiles p
    where p.id = auth.uid() and p.role::text = 'student' and p.grade = question_explanations.grade
  )
);

drop policy if exists "Teachers manage question explanations" on public.question_explanations;
create policy "Teachers manage question explanations"
on public.question_explanations for all to authenticated
using (
  exists (select 1 from public.profiles p where p.id = auth.uid() and p.role::text = 'teacher')
)
with check (
  exists (select 1 from public.profiles p where p.id = auth.uid() and p.role::text = 'teacher')
);

-- Mistake notebook: owner can read and mark understood, but cannot
-- insert fabricated correct answers or delete learning history.
drop policy if exists "Students read their own mistakes" on public.student_mistakes;
create policy "Students read their own mistakes"
on public.student_mistakes for select to authenticated
using (student_id = auth.uid());

drop policy if exists "Students mark their own mistakes understood" on public.student_mistakes;
create policy "Students mark their own mistakes understood"
on public.student_mistakes for update to authenticated
using (student_id = auth.uid())
with check (student_id = auth.uid());

drop policy if exists "Students read their own topic mastery" on public.student_topic_mastery;
create policy "Students read their own topic mastery"
on public.student_topic_mastery for select to authenticated
using (student_id = auth.uid());

drop policy if exists "Students read their own exam attempts" on public.exam_attempts;
create policy "Students read their own exam attempts"
on public.exam_attempts for select to authenticated
using (student_id = auth.uid());

drop policy if exists "Students read their own exam questions" on public.exam_attempt_questions;
create policy "Students read their own exam questions"
on public.exam_attempt_questions for select to authenticated
using (
  exists (
    select 1 from public.exam_attempts a
    where a.id = exam_attempt_questions.exam_attempt_id and a.student_id = auth.uid()
  )
);

drop policy if exists "Students read their own exam responses" on public.exam_attempt_responses;
create policy "Students read their own exam responses"
on public.exam_attempt_responses for select to authenticated
using (
  exists (
    select 1
    from public.exam_attempt_questions q
    join public.exam_attempts a on a.id = q.exam_attempt_id
    where q.id = exam_attempt_responses.exam_attempt_question_id
      and a.student_id = auth.uid()
  )
);

-- No authenticated policy or table grant is given for exam_response_grading.
-- Grading details and correct answers remain server-only.

drop policy if exists "Authenticated users read achievement catalogue" on public.achievement_definitions;
create policy "Authenticated users read achievement catalogue"
on public.achievement_definitions for select to authenticated
using (true);

drop policy if exists "Students read their own achievements" on public.student_achievements;
create policy "Students read their own achievements"
on public.student_achievements for select to authenticated
using (student_id = auth.uid());

drop policy if exists "Authenticated users read active avatar characters" on public.avatar_characters;
create policy "Authenticated users read active avatar characters"
on public.avatar_characters for select to authenticated
using (is_active = true);

drop policy if exists "Authenticated users read active avatar skins" on public.avatar_skins;
create policy "Authenticated users read active avatar skins"
on public.avatar_skins for select to authenticated
using (is_active = true);

drop policy if exists "Students read their unlocked characters" on public.student_unlocked_characters;
create policy "Students read their unlocked characters"
on public.student_unlocked_characters for select to authenticated
using (student_id = auth.uid());

drop policy if exists "Students read their unlocked skins" on public.student_unlocked_skins;
create policy "Students read their unlocked skins"
on public.student_unlocked_skins for select to authenticated
using (student_id = auth.uid());

drop policy if exists "Students read their avatar profile" on public.student_avatar_profiles;
create policy "Students read their avatar profile"
on public.student_avatar_profiles for select to authenticated
using (student_id = auth.uid());

-- No client write policies are intentionally created for mastery,
-- achievements, unlocks, exam setup/submission, or avatar selection.
-- Phase 2 will expose narrowly-scoped SECURITY DEFINER RPCs that
-- validate ownership, calculate results, and award rewards.

commit;

-- Verification query (run separately after this migration):
-- select table_name from information_schema.tables
-- where table_schema = 'public'
-- and table_name in (
--   'question_explanations','student_mistakes','student_topic_mastery',
--   'exam_attempts','exam_attempt_questions','exam_attempt_responses',
--   'exam_response_grading','achievement_definitions','student_achievements',
--   'avatar_characters','avatar_skins','student_unlocked_characters',
--   'student_unlocked_skins','student_avatar_profiles'
-- )
-- order by table_name;
