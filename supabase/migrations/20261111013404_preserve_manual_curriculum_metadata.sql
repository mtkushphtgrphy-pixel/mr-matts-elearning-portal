create or replace function public.parse_resource_curriculum_metadata()
returns trigger
language plpgsql
set search_path = public
as $$
declare
  v_title text;
  v_unit text[];
  v_lesson text[];
  v_unit_label text;
  v_lesson_label text;
  v_inferred_unit text;
begin
  v_title := btrim(regexp_replace(coalesce(new.title, ''), '[[:space:]]*[[][^]]+[]][[:space:]]*$', '', 'i'));

  if new.curriculum_unit_number is null or new.curriculum_unit_title is null then
    v_unit := regexp_match(v_title, 'unit[[:space:]]*([0-9]+([[:space:]]*[&/][[:space:]]*[0-9]+)?)', 'i');
    if v_unit is not null then
      if new.curriculum_unit_number is null then
        new.curriculum_unit_number := regexp_replace(v_unit[1], '[[:space:]]+', '', 'g');
      end if;
      if new.curriculum_unit_title is null then
        v_unit_label := regexp_replace(v_title, '^.*unit[[:space:]]*[0-9]+[[:space:]]*[&/]?[[:space:]]*[0-9]*[[:space:]:：-]*', '', 'i');
        v_unit_label := btrim(regexp_replace(v_unit_label, '[[:space:]]*l(esson)?[[:space:]]*[0-9]+.*$', '', 'i'));
        new.curriculum_unit_title := nullif(btrim(regexp_replace(v_unit_label, '[-:：]+$', '')), '');
      end if;
    elsif new.curriculum_unit_title is null then
      v_unit_label := regexp_replace(v_title, '[[:space:]]*l(esson)?[[:space:]]*[0-9]+.*$', '', 'i');
      new.curriculum_unit_title := nullif(btrim(v_unit_label), '');
    end if;
  end if;

  if new.curriculum_unit_number is null and new.curriculum_unit_title is not null then
    select case when count(distinct r.curriculum_unit_number) = 1 then max(r.curriculum_unit_number) end
      into v_inferred_unit
      from public.resources r
     where r.grade = new.grade
       and lower(btrim(r.subject)) = lower(btrim(new.subject))
       and lower(btrim(coalesce(r.curriculum_unit_title, ''))) = lower(btrim(new.curriculum_unit_title))
       and r.curriculum_unit_number is not null;
    new.curriculum_unit_number := v_inferred_unit;
  end if;

  if new.curriculum_lesson_number is null or new.curriculum_lesson_title is null then
    v_lesson := regexp_match(v_title, 'l(esson)?[[:space:]]*([0-9]+)[[:space:]:：-]*(.*)$', 'i');
    if v_lesson is not null then
      if new.curriculum_lesson_number is null then
        new.curriculum_lesson_number := v_lesson[2]::integer;
      end if;
      if new.curriculum_lesson_title is null then
        v_lesson_label := btrim(regexp_replace(v_lesson[3], '[[:space:]]+(video|notes|pdf|presentation|slides)$', '', 'i'));
        v_lesson_label := btrim(regexp_replace(v_lesson_label, '[[:space:]]*[[][^]]+[]][[:space:]]*$', '', 'i'));
        new.curriculum_lesson_title := nullif(v_lesson_label, '');
      end if;
    end if;
  end if;

  if new.curriculum_lesson_number is not null then
    new.curriculum_lesson_key := concat_ws('|',
      new.grade::text,
      lower(btrim(new.subject)),
      coalesce(new.curriculum_unit_number, lower(coalesce(new.curriculum_unit_title, 'unassigned'))),
      new.curriculum_lesson_number::text
    );
  else
    new.curriculum_lesson_key := null;
  end if;
  return new;
end;
$$;

update public.resources set title = title where title is not null;