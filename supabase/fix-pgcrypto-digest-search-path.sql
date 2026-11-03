-- Fix pgcrypto function resolution in XP triggers/RPCs.
-- Supabase commonly installs pgcrypto in the extensions schema. These
-- SECURITY DEFINER routines previously searched only public/pg_temp, so
-- digest(text, text) could not be resolved when an exam was submitted.
--
-- Run once in the Supabase SQL Editor as project owner.

begin;

create schema if not exists extensions;
create extension if not exists pgcrypto with schema extensions;

alter function public.award_exam_completion_xp()
  set search_path = public, extensions, pg_temp;

alter function public.record_flashcard_xp_event(uuid, text)
  set search_path = public, extensions, pg_temp;

commit;
