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