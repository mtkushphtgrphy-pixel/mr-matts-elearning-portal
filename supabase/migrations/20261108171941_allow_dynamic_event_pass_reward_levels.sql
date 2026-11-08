alter table public.limited_time_event_pass_rewards drop constraint if exists limited_time_event_pass_rewards_level_check;
alter table public.limited_time_event_pass_rewards add constraint limited_time_event_pass_rewards_level_check check(level>=1 and level<=300);
