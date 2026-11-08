drop policy if exists "Teachers read active lootbox catalog" on public.avatar_lootbox_catalog;
create policy "Teachers read active lootbox catalog"
on public.avatar_lootbox_catalog
for select
to authenticated
using (public.is_portal_teacher());
grant select on public.avatar_lootbox_catalog to authenticated;
