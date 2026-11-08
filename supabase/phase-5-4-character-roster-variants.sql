-- Phase 5.4: canonical character roster and male/female variant catalogue.
-- Preserves existing character slugs, skin records, ownership and profile rows.
-- Artwork paths remain NULL until approved assets are uploaded.

begin;

create table if not exists public.avatar_character_variants (
  slug text primary key,
  character_slug text not null references public.avatar_characters(slug) on update cascade on delete cascade,
  variant_code text not null check (variant_code in ('male','female')),
  display_name text not null,
  description text,
  asset_path text,
  reference_url text,
  display_order integer not null default 0,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  unique (character_slug, variant_code)
);

create index if not exists avatar_character_variants_character_idx
  on public.avatar_character_variants(character_slug, display_order);

alter table public.avatar_character_variants enable row level security;
drop policy if exists avatar_character_variants_authenticated_read on public.avatar_character_variants;
create policy avatar_character_variants_authenticated_read
  on public.avatar_character_variants for select to authenticated using (is_active = true);
grant select on public.avatar_character_variants to authenticated;

insert into public.avatar_characters
  (slug,name,description,display_order,is_default,is_active)
values
('explorer','The Explorer','Adventurous explorer in a safari hat with a backpack, pointing forward.',1,true,true),
('scientist','The Mad Scientist','Wild white hair, goggles and glowing green and pink potions.',2,false,true),
('guardian','The Guardian','Silver knight armour, blue plume and shield with a tower emblem.',3,false,true),
('enchanter','The Enchanter','Purple-hooded mage with floating magical runes.',4,false,true),
('alchemist','The Alchemist','Red-haired girl with goggles, brown apron and glowing flasks.',5,false,true),
('cartographer','The Cartographer','Boy in a red beret with rolled maps and a golden compass.',6,false,true),
('botanist','The Botanist','Green-haired girl in a straw hat, holding a plant and magnifying glass.',7,false,true),
('astronomer','The Astronomer','Blue-hooded figure with a starry cloak and telescope.',8,false,true),
('engineer','The Engineer','Boy with goggles on his head, a wrench and glowing holographic blueprint.',9,false,true),
('historian','The Historian','Scholar with glasses, books under one arm and a golden pocket watch.',10,false,true),
('detective','The Detective','Investigator in a deerstalker hat and trench coat, with magnifying glass and notebook.',11,false,true),
('ranger','The Ranger','Green-hooded archer with a bow and quiver of arrows.',12,false,true),
('chronomancer','The Chronomancer','Unlockable white-haired time mage with glowing hourglass staff and floating gears.',13,false,true),
('elementalist','The Elementalist','Unlockable mage surrounded by fire, water, earth and air orbs.',14,false,true),
('archivist','The Archivist','Unlockable silver-haired scholar in dark blue robes with floating glowing scrolls.',15,false,true),
('phoenix_scholar','The Phoenix Scholar','Unlockable red-haired girl holding an open book, wreathed in soft golden flames.',16,false,true),
('rkbot','RkBot','Special robot character with mecha-inspired male and chibi-inspired female designs.',17,false,true)
on conflict (slug) do update set
  name=excluded.name, description=excluded.description,
  display_order=excluded.display_order, is_default=excluded.is_default, is_active=true;

insert into public.avatar_character_variants
  (slug,character_slug,variant_code,display_name,description,asset_path,reference_url,display_order,is_active)
select c.slug || '_' || v.code, c.slug, v.code, c.name || ' — ' || v.label,
       v.description, null, v.reference_url, v.display_order, true
from public.avatar_characters c
cross join (values
  ('male','Male','Male character variant.',null::text,1),
  ('female','Female','Female character variant.',null::text,2)
) v(code,label,description,reference_url,display_order)
where c.slug in ('explorer','scientist','guardian','enchanter','alchemist','cartographer','botanist','astronomer','engineer','historian','detective','ranger','chronomancer','elementalist','archivist','phoenix_scholar','rkbot')
on conflict (slug) do update set
  display_name=excluded.display_name, is_active=true;

update public.avatar_character_variants
set description='Mecha-inspired robot design based on the supplied Behance character-concept reference.',
    reference_url='https://www.behance.net/gallery/68647517/Character-Concept-Mecha-for-Animation'
where slug='rkbot_male';

update public.avatar_character_variants
set description='Chibi-inspired female robot design based on the supplied robot concept-art reference.',
    reference_url='https://i.pinimg.com/236x/a8/43/c5/a843c578f33926c062cf7f20bc27e6f6.jpg'
where slug='rkbot_female';

alter table public.student_avatar_profiles
  add column if not exists selected_variant_slug text;

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conrelid='public.student_avatar_profiles'::regclass
      and conname='student_avatar_profiles_selected_variant_fk'
  ) then
    alter table public.student_avatar_profiles
      add constraint student_avatar_profiles_selected_variant_fk
      foreign key (selected_variant_slug)
      references public.avatar_character_variants(slug)
      on update cascade on delete set null;
  end if;
end;
$$;

create index if not exists student_avatar_profiles_variant_idx
  on public.student_avatar_profiles(selected_variant_slug);

commit;

-- Verification: 17 active characters and 34 active variants.
-- select count(*) from public.avatar_characters where is_active=true;
-- select count(*) from public.avatar_character_variants where is_active=true;
