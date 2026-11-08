-- Flashcard difficulty metadata and revised per-deck XP limit.
-- Run this migration once in the Supabase SQL Editor.
begin;
alter table public.student_flashcard_decks add column if not exists difficulty text;
do $$
begin
 if not exists(select 1 from pg_constraint where conrelid='public.student_flashcard_decks'::regclass and conname='student_flashcard_decks_difficulty_check') then
  alter table public.student_flashcard_decks add constraint student_flashcard_decks_difficulty_check
   check(difficulty is null or difficulty in ('foundations','upper-level','mastery'));
 end if;
end;
$$;
create or replace function public.record_flashcard_xp_event(p_deck_id uuid,p_card_front text)
returns integer language plpgsql security definer set search_path=public,pg_temp as $$
declare
 v_uid uuid:=auth.uid(); v_cards jsonb; v_front text:=left(trim(coalesce(p_card_front,'')),4000);
 v_fingerprint text; v_inserted integer; v_count integer;
begin
 if v_uid is null then raise exception 'Authentication required'; end if;
 if v_front='' then raise exception 'Flashcard content is required'; end if;
 select d.cards into v_cards from public.student_flashcard_decks d join public.profiles p on p.id=d.student_id
 where d.id=p_deck_id and d.student_id=v_uid and p.role::text='student' and p.grade=d.grade for update of d;
 if v_cards is null then raise exception 'Flashcard deck not found'; end if;
 if not exists(select 1 from jsonb_array_elements(v_cards) card where coalesce(card->>'front',card->>'question',card->>'term')=v_front) then
  raise exception 'That card is not part of this deck';
 end if;
 v_fingerprint:=encode(digest(lower(trim(v_front)),'sha256'),'hex');
 insert into public.student_flashcard_xp_events(student_id,deck_id,card_fingerprint)
 values(v_uid,p_deck_id,v_fingerprint) on conflict(student_id,deck_id,card_fingerprint) do nothing;
 get diagnostics v_inserted=row_count;
 if v_inserted=0 then return 0; end if;
 select count(*) into v_count from public.student_flashcard_xp_events where student_id=v_uid and deck_id=p_deck_id;
 if v_count>20 then return 0; end if;
 perform public._apply_student_xp(v_uid,'flashcard',p_deck_id::text||':'||v_fingerprint,1,jsonb_build_object('deck_id',p_deck_id));
 return 1;
end;
$$;
revoke all on function public.record_flashcard_xp_event(uuid,text) from public,anon;
grant execute on function public.record_flashcard_xp_event(uuid,text) to authenticated;
commit;
