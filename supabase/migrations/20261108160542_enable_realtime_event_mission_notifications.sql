-- Stream published event and mission changes to student tabs so mission
-- notifications can update without waiting for the polling fallback.
alter publication supabase_realtime
  add table public.limited_time_events, public.limited_time_event_objectives;
