-- Curriculum lesson identity and teacher-facing lesson mastery.
alter table public.resources add column if not exists curriculum_unit_number text,
 add column if not exists curriculum_unit_title text,
 add column if not exists curriculum_lesson_number integer,
 add column if not exists curriculum_lesson_title text,
 add column if not exists curriculum_lesson_key text;
create or replace function public.parse_resource_curriculum_metadata()
returns trigger language plpgsql set search_path=public as $$
declare v_title text; v_unit text[]; v_lesson text[]; v_unit_label text; v_lesson_label text;
begin
  v_title:=btrim(regexp_replace(coalesce(new.title,''), '[[:space:]]*[[][^]]+[]][[:space:]]*$', '', 'i'));
  v_unit:=regexp_match(v_title,'unit[[:space:]]*([0-9]+([[:space:]]*[&/][[:space:]]*[0-9]+)?)','i');
  v_lesson:=regexp_match(v_title,'l(esson)?[[:space:]]*([0-9]+)[[:space:]:：-]*(.*)$','i');
  if v_unit is not null then
    new.curriculum_unit_number:=regexp_replace(v_unit[1],'[[:space:]]+','','g');
    v_unit_label:=regexp_replace(v_title,'^.*unit[[:space:]]*[0-9]+[[:space:]]*[&/]?[[:space:]]*[0-9]*[[:space:]:：-]*','','i');
    v_unit_label:=btrim(regexp_replace(v_unit_label,'[[:space:]]*l(esson)?[[:space:]]*[0-9]+.*$','','i'));
    new.curriculum_unit_title:=nullif(btrim(regexp_replace(v_unit_label,'[-:：]+$','')),'');
  else
    v_unit_label:=regexp_replace(v_title,'[[:space:]]*l(esson)?[[:space:]]*[0-9]+.*$','','i');
    new.curriculum_unit_title:=nullif(btrim(v_unit_label),'');
  end if;
  if v_lesson is not null then
    new.curriculum_lesson_number:=v_lesson[2]::integer;
    v_lesson_label:=btrim(regexp_replace(v_lesson[3],'[[:space:]]+(video|notes|pdf|presentation|slides)$','','i'));
    v_lesson_label:=btrim(regexp_replace(v_lesson_label,'[[:space:]]*[[][^]]+[]][[:space:]]*$','','i'));
    new.curriculum_lesson_title:=nullif(v_lesson_label,'');
  end if;
  if new.curriculum_lesson_number is not null then
    new.curriculum_lesson_key:=concat_ws('|',new.grade::text,lower(btrim(new.subject)),
      coalesce(new.curriculum_unit_number,lower(coalesce(new.curriculum_unit_title,''))),
      new.curriculum_lesson_number::text,
      regexp_replace(lower(coalesce(new.curriculum_lesson_title,'')),'[^a-z0-9]+','','g'));
  else new.curriculum_lesson_key:=null; end if;
  return new;
end; $$;
drop trigger if exists resources_parse_curriculum_metadata on public.resources;
create trigger resources_parse_curriculum_metadata before insert or update of title,grade,subject on public.resources
for each row execute function public.parse_resource_curriculum_metadata();
update public.resources set title=title where title is not null;
create index if not exists resources_curriculum_lesson_idx on public.resources(grade,subject,curriculum_lesson_key)
where published is true and curriculum_lesson_key is not null;
create or replace function public.get_teacher_student_lesson_mastery(p_student_id uuid)
returns jsonb language plpgsql security definer set search_path=public as $$
declare v_teacher_id uuid:=auth.uid(); v_grade smallint; v_result jsonb;
begin
  if v_teacher_id is null then raise exception 'Authentication required'; end if;
  if not exists(select 1 from public.profiles where id=v_teacher_id and role::text='teacher') then raise exception 'Teacher access required'; end if;
  select grade into v_grade from public.profiles where id=p_student_id and role::text='student' and grade in (9,11);
  if not found then raise exception 'Student profile not found'; end if;
  with lesson_resources as (
    select r.grade,r.subject,max(r.curriculum_unit_number) curriculum_unit_number,
      max(r.curriculum_unit_title) curriculum_unit_title,max(r.curriculum_lesson_number) curriculum_lesson_number,
      max(r.curriculum_lesson_title) curriculum_lesson_title,r.curriculum_lesson_key,
      min(r.created_at) first_published_at,max(r.created_at) last_resource_at,
      count(*)::integer resource_count,array_agg(distinct r.resource_type order by r.resource_type) resource_types
    from public.resources r
    where r.published is true and r.grade=v_grade and r.curriculum_lesson_key is not null
      and r.resource_type in ('presentation','notes','video')
    group by r.grade,r.subject,r.curriculum_lesson_key
  ), lessons as (
    select lr.*,coalesce(m.questions_attempted,0)::integer questions_attempted,
      coalesce(m.questions_correct,0)::integer questions_correct,
      case when coalesce(m.questions_attempted,0)>0 then round(100.0*m.questions_correct/nullif(m.questions_attempted,0),1) else null end mastery_percent,
      m.last_practised_at,m.mastered_at
    from lesson_resources lr
    left join lateral (
      select sum(stm.questions_attempted)::integer questions_attempted,sum(stm.questions_correct)::integer questions_correct,
        max(stm.last_practised_at) last_practised_at,max(stm.mastered_at) mastered_at
      from public.student_topic_mastery stm
      where stm.student_id=p_student_id and stm.grade=lr.grade
        and lower(btrim(stm.subject))=lower(btrim(lr.subject))
        and regexp_replace(lower(btrim(stm.topic)),'[^a-z0-9]+','','g')
          =regexp_replace(lower(btrim(coalesce(lr.curriculum_lesson_title,''))),'[^a-z0-9]+','','g')
    ) m on true
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'grade',grade,'subject',subject,'unit_number',curriculum_unit_number,
    'unit_title',coalesce(curriculum_unit_title,'Unit '||coalesce(curriculum_unit_number,'—')),
    'lesson_number',curriculum_lesson_number,'lesson_title',coalesce(curriculum_lesson_title,'Lesson '||curriculum_lesson_number),
    'lesson_key',curriculum_lesson_key,'resource_count',resource_count,'resource_types',resource_types,
    'questions_attempted',questions_attempted,'questions_correct',questions_correct,
    'mastery_percent',mastery_percent,'assessed',questions_attempted>0,
    'last_practised_at',last_practised_at,'mastered_at',mastered_at
  ) order by coalesce(curriculum_unit_number,'999'),curriculum_unit_title,curriculum_lesson_number),'[]'::jsonb)
  into v_result from lessons;
  return v_result;
end; $$;
revoke all on function public.get_teacher_student_lesson_mastery(uuid) from public,anon;
grant execute on function public.get_teacher_student_lesson_mastery(uuid) to authenticated;