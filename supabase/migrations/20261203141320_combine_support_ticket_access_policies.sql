drop policy if exists "Customers read own support tickets" on public.support_tickets;
drop policy if exists "Staff read all support tickets" on public.support_tickets;
create policy "Customers and staff read permitted support tickets"
  on public.support_tickets for select to authenticated
  using (
    customer_id = (select auth.uid())
    or exists (
      select 1 from public.staff_roles sr
      where sr.user_id = (select auth.uid()) and sr.role in ('admin', 'employee')
    )
  );

drop policy if exists "Customers read public support messages on own tickets" on public.support_messages;
drop policy if exists "Staff read all support messages" on public.support_messages;
create policy "Customers and staff read permitted support messages"
  on public.support_messages for select to authenticated
  using (
    (
      is_internal = false
      and exists (
        select 1 from public.support_tickets t
        where t.id = support_messages.ticket_id
          and t.customer_id = (select auth.uid())
      )
    )
    or exists (
      select 1 from public.staff_roles sr
      where sr.user_id = (select auth.uid()) and sr.role in ('admin', 'employee')
    )
  );

drop policy if exists "Customers reply to own support tickets" on public.support_messages;
drop policy if exists "Staff reply to support tickets" on public.support_messages;
create policy "Customers and staff insert permitted support messages"
  on public.support_messages for insert to authenticated
  with check (
    (
      sender_id = (select auth.uid())
      and sender_role = 'customer'
      and is_internal = false
      and exists (
        select 1 from public.support_tickets t
        where t.id = support_messages.ticket_id
          and t.customer_id = (select auth.uid())
          and t.status not in ('resolved', 'closed')
      )
    )
    or (
      sender_id = (select auth.uid())
      and sender_role = 'staff'
      and exists (
        select 1 from public.staff_roles sr
        where sr.user_id = (select auth.uid()) and sr.role in ('admin', 'employee')
      )
    )
  );

notify pgrst, 'reload schema';
