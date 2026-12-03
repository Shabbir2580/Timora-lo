-- Product deletion is an irreversible inventory action.
-- The admin UI already restricts permanent deletion to admins; enforce the same
-- boundary in PostgreSQL so employees cannot bypass the UI through the Data API.
begin;

drop policy if exists "Staff can delete products" on public.products;

create policy "Admins can delete products"
  on public.products
  for delete
  to authenticated
  using (
    exists (
      select 1
      from public.staff_roles sr
      where sr.user_id = (select auth.uid())
        and sr.role = 'admin'
    )
  );

commit;
