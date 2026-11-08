-- Enforce >=80% scores for quiz/exam missions and unique quiz IDs per mission period.
-- Daily/weekly period scoping permits a quiz to be reused in a later period.

CREATE OR REPLACE FUNCTION public.record_limited_event_progress(
 p_student_id uuid,
 p_objective_type text,
 p_source_key text,
 p_amount bigint DEFAULT 1
) RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public','pg_temp'
AS $function$
declare
 v_objective record;
 v_event record;
 v_added integer:=0;
 v_inserted integer:=0;
 v_period_start date;
 v_period_value bigint;
 v_mission_source_key text;
 v_award_id uuid;
 v_ledger_id uuid;
 v_bpxp integer;
 v_remainder integer;
 v_raw numeric;
begin
 if p_student_id is null or p_amount is null or p_amount<=0 or p_source_key is null then return 0; end if;
 if not exists(select 1 from public.profiles p where p.id=p_student_id and p.role::text='student' and p.grade in (9,11)) then return 0; end if;

 if p_objective_type='xp_earned' then
  for v_event in
   select e.id,e.regular_xp_to_bpxp_percent
   from public.limited_time_events e
   join public.profiles p on p.id=p_student_id
   where e.status='published' and now() between e.starts_at and e.ends_at
    and (e.grade_scope='shared' or e.grade_scope=p.grade::text)
  loop
   insert into public.student_event_pass_progress(event_id,student_id)
   values(v_event.id,p_student_id) on conflict(event_id,student_id) do nothing;

   select regular_xp_remainder into v_remainder
   from public.student_event_pass_progress
   where event_id=v_event.id and student_id=p_student_id for update;

   v_raw:=p_amount*greatest(0,coalesce(v_event.regular_xp_to_bpxp_percent,0))+coalesce(v_remainder,0);
   v_bpxp:=floor(v_raw/100.0)::integer;

   update public.student_event_pass_progress
   set regular_xp_remainder=mod(v_raw::bigint,100)::integer,updated_at=now()
   where event_id=v_event.id and student_id=p_student_id;

   if v_bpxp>0 then
    insert into public.student_event_bpxp_ledger(event_id,student_id,source_type,source_key,amount)
    values(v_event.id,p_student_id,'regular_xp_conversion','regular-xp:'||p_source_key,v_bpxp)
    on conflict(event_id,student_id,source_key) do nothing returning id into v_ledger_id;

    if v_ledger_id is not null then
     update public.student_event_pass_progress
     set regular_xp_bpxp=coalesce(regular_xp_bpxp,0)+v_bpxp,updated_at=now()
     where event_id=v_event.id and student_id=p_student_id;
    end if;
    v_ledger_id:=null;
   end if;
  end loop;
 end if;

 for v_objective in
  select o.id,o.event_id,o.verification_mode,o.mission_period,o.target,o.bpxp_reward
  from public.limited_time_event_objectives o
  join public.limited_time_events e on e.id=o.event_id
  join public.profiles p on p.id=p_student_id
  where o.objective_type=p_objective_type and o.is_battle_pass_mission=true and e.status='published'
   and now() between e.starts_at and e.ends_at and p.role='student'
   and (e.grade_scope='shared' or e.grade_scope=p.grade::text)
   and o.verification_mode in ('automatic','both')
 loop
  v_period_start:=case when v_objective.mission_period='daily'
   then (now() at time zone 'Asia/Phnom_Penh')::date
   else date_trunc('week',now() at time zone 'Asia/Phnom_Penh')::date end;

  -- Quiz source keys are quiz IDs, not attempt IDs. The period suffix makes
  -- repeats idempotent within a daily/weekly mission but resets next period.
  v_mission_source_key:=p_source_key||':period:'||v_period_start::text;

  insert into public.student_event_progress_events(event_id,objective_id,student_id,source_key,amount)
  values(v_objective.event_id,v_objective.id,p_student_id,v_mission_source_key,p_amount)
  on conflict(event_id,objective_id,student_id,source_key) do nothing;
  get diagnostics v_inserted=row_count;

  if v_inserted>0 then
   insert into public.student_event_progress(event_id,objective_id,student_id,current_value)
   values(v_objective.event_id,v_objective.id,p_student_id,p_amount)
   on conflict(event_id,objective_id,student_id) do update
    set current_value=public.student_event_progress.current_value+excluded.current_value,updated_at=now();

   insert into public.student_event_mission_period_progress(event_id,objective_id,student_id,period_start,current_value)
   values(v_objective.event_id,v_objective.id,p_student_id,v_period_start,p_amount)
   on conflict(event_id,objective_id,student_id,period_start) do update
    set current_value=public.student_event_mission_period_progress.current_value+excluded.current_value,updated_at=now()
   returning current_value into v_period_value;

   if v_objective.bpxp_reward>0 and v_period_value>=v_objective.target then
    update public.student_event_mission_period_progress
    set completed_at=coalesce(completed_at,now()),bpxp_awarded=v_objective.bpxp_reward,updated_at=now()
    where event_id=v_objective.event_id and objective_id=v_objective.id and student_id=p_student_id
     and period_start=v_period_start and bpxp_awarded=0 returning id into v_award_id;

    if v_award_id is not null then
     insert into public.student_event_bpxp_ledger(event_id,student_id,source_type,source_key,source_id,amount)
     values(v_objective.event_id,p_student_id,'mission_completion',
      'mission:'||v_objective.id::text||':'||v_period_start::text,v_objective.id,v_objective.bpxp_reward)
     on conflict(event_id,student_id,source_key) do nothing returning id into v_ledger_id;

     if v_ledger_id is not null then
      insert into public.student_event_pass_progress(event_id,student_id,mission_bpxp)
      values(v_objective.event_id,p_student_id,v_objective.bpxp_reward)
      on conflict(event_id,student_id) do update
       set mission_bpxp=coalesce(public.student_event_pass_progress.mission_bpxp,0)+excluded.mission_bpxp,
        updated_at=now();
     end if;
     v_ledger_id:=null;
    end if;
    v_award_id:=null;
   end if;
   v_added:=v_added+1;
  end if;
 end loop;
 return v_added;
end;
$function$;

CREATE OR REPLACE FUNCTION public.track_limited_event_quiz()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public','pg_temp'
AS $function$
declare
 v_quiz_id uuid;
begin
 v_quiz_id:=coalesce(new.quiz_id,new.content_id);
 if new.completed is true
    and coalesce(new.max_score,0)>0
    and coalesce(new.score,0)>=coalesce(new.max_score,0)*0.80
    and v_quiz_id is not null
    and (tg_op='INSERT' or old.completed is distinct from true) then
  perform public.record_limited_event_progress(
   coalesce(new.student_id,new.user_id),'quiz_completion',v_quiz_id::text,1
  );
 end if;
 return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.track_limited_event_exam()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public','pg_temp'
AS $function$
declare
 v_has_unmarked_written_response boolean:=false;
begin
 if new.status='graded' and new.submitted_at is not null
    and coalesce(new.max_score,0)>0
    and coalesce(new.score,0)>=coalesce(new.max_score,0)*0.80 then

  -- AI-generated papers are first marked on objective items. Wait for every
  -- non-empty written response to finish AI marking before using the score.
  if new.generation_source='ai' then
   select exists(
    select 1
    from public.exam_attempt_questions q
    join public.exam_attempt_responses r on r.exam_attempt_question_id=q.id
    left join public.exam_response_grading g on g.exam_attempt_question_id=q.id
    where q.exam_attempt_id=new.id
      and lower(coalesce(q.question_snapshot->>'question_type','')) not in
       ('mcq','multiple_choice','true_false','true/false')
      and length(btrim(coalesce(r.student_answer,'')))>0
      and (g.exam_attempt_question_id is null
       or coalesce(g.feedback,'')='Written response awaiting examiner marking.')
   ) into v_has_unmarked_written_response;
  end if;

  if not v_has_unmarked_written_response then
   perform public.record_limited_event_progress(new.student_id,'exam_completion',new.id::text,1);
  end if;
 end if;
 return new;
end;
$function$;
