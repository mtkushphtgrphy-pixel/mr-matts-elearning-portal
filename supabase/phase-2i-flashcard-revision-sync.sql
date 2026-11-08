-- Phase 2i — Flashcard "Study again" → My Revision / My Mistakes
-- Run this once in the Supabase SQL Editor after Phase 2h flashcards.

create table if not exists public.student_flashcard_reviews (
  id uuid primary key default gen_random_uuid(),
  student_id uuid not null references public.profiles(id) on delete cascade,
  deck_id uuid not null references public.student_flashcard_decks(id) on delete cascade,
  deck_title text not null,
  card_front text not null,
  card_back text not null,
  topic text,
  occurrence_count integer not null default 1 check (occurrence_count > 0),
  first_marked_at timestamptz not null default now(),
  last_marked_at timestamptz not null default now(),
  understood_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (student_id, deck_id, card_front)
);

create index if not exists student_flashcard_reviews_student_recent_idx
  on public.student_flashcard_reviews (student_id, last_marked_at desc);

alter table public.student_flashcard_reviews enable row level security;
grant select, update on public.student_flashcard_reviews to authenticated;

drop policy if exists "Students read their own flashcard reviews" on public.student_flashcard_reviews;
create policy "Students read their own flashcard reviews"
on public.student_flashcard_reviews for select to authenticated
using (student_id = auth.uid());

drop policy if exists "Students update their own flashcard reviews" on public.student_flashcard_reviews;
create policy "Students update their own flashcard reviews"
on public.student_flashcard_reviews for update to authenticated
using (student_id = auth.uid())
with check (student_id = auth.uid());

-- Writes happen through this owner-checked function so students cannot
-- create review entries against another student's deck.
create or replace function public.save_flashcard_for_review(
  p_deck_id uuid,
  p_deck_title text,
  p_card_front text,
  p_card_back text,
  p_topic text default null
)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  v_student_id uuid := auth.uid();
  v_review_id uuid;
begin
  if v_student_id is null then
    raise exception 'You must be signed in to save a flashcard for review.';
  end if;

  if not exists (
    select 1 from public.profiles p
    where p.id = v_student_id and p.role::text = 'student'
  ) then
    raise exception 'Only student accounts can save flashcards for review.';
  end if;

  if not exists (
    select 1 from public.student_flashcard_decks d
    where d.id = p_deck_id and d.student_id = v_student_id
  ) then
    raise exception 'This flashcard deck does not belong to your account.';
  end if;

  if nullif(trim(p_card_front), '') is null or nullif(trim(p_card_back), '') is null then
    raise exception 'The flashcard question and answer are required.';
  end if;

  insert into public.student_flashcard_reviews (
    student_id, deck_id, deck_title, card_front, card_back, topic
  )
  values (
    v_student_id, p_deck_id, left(coalesce(p_deck_title, 'Flashcards'), 100),
    left(p_card_front, 4000), left(p_card_back, 4000), left(nullif(trim(p_topic), ''), 140)
  )
  on conflict (student_id, deck_id, card_front)
  do update set
    deck_title = excluded.deck_title,
    card_back = excluded.card_back,
    topic = excluded.topic,
    occurrence_count = public.student_flashcard_reviews.occurrence_count + 1,
    last_marked_at = now(),
    understood_at = null,
    updated_at = now()
  returning id into v_review_id;

  return v_review_id;
end;
$$;

revoke all on function public.save_flashcard_for_review(uuid, text, text, text, text) from public;
grant execute on function public.save_flashcard_for_review(uuid, text, text, text, text) to authenticated;
