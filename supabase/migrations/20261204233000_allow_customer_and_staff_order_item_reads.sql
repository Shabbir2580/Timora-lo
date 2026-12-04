-- Allow customers and authorized Timora staff to read the item rows
-- belonging to orders they are permitted to view. Checkout writes remain RPC-only.
alter table public.order_items enable row level security;

drop policy if exists "Customers and staff can read order items" on public.order_items;
create policy "Customers and staff can read order items"
on public.order_items
for select
to authenticated
using (
  exists (
    select 1
    from public.orders o
    where o.id = order_items.order_id
      and o.customer_id = (select auth.uid())
  )
  or exists (
    select 1
    from public.staff_roles sr
    where sr.user_id = (select auth.uid())
      and sr.role in ('admin', 'employee')
  )
);

grant select on public.order_items to authenticated;
