create table if not exists public.support_tickets (
  id uuid primary key default gen_random_uuid(),
  ticket_number bigint generated always as identity unique,
  customer_id uuid not null references auth.users(id) on delete cascade,
  order_id uuid references public.orders(id) on delete set null,
  subject text not null check (char_length(btrim(subject)) between 5 and 120),
  category text not null check (category in ('product', 'order', 'payment', 'delivery', 'return', 'account', 'other')),
  initial_message text not null check (char_length(btrim(initial_message)) between 10 and 3000),
  status text not null default 'open' check (status in ('open', 'in_progress', 'waiting_customer', 'resolved', 'closed')),
  priority text not null default 'normal' check (priority in ('low', 'normal', 'high')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  last_message_at timestamptz not null default now()
);

create index if not exists support_tickets_customer_updated_idx
  on public.support_tickets (customer_id, updated_at desc);
create index if not exists support_tickets_status_updated_idx
  on public.support_tickets (status, updated_at desc);
create index if not exists support_tickets_order_idx
  on public.support_tickets (order_id);

create table if not exists public.support_messages (
  id uuid primary key default gen_random_uuid(),
  ticket_id uuid not null references public.support_tickets(id) on delete cascade,
  sender_id uuid references auth.users(id) on delete set null,
  sender_role text not null check (sender_role in ('customer', 'staff')),
  body text not null check (char_length(btrim(body)) between 1 and 3000),
  is_internal boolean not null default false,
  created_at timestamptz not null default now()
);

create index if not exists support_messages_ticket_created_idx
  on public.support_messages (ticket_id, created_at asc);

alter table public.support_tickets enable row level security;
alter table public.support_messages enable row level security;
revoke all on public.support_tickets, public.support_messages from anon, authenticated;
grant select, insert, update on public.support_tickets to authenticated;
grant select, insert on public.support_messages to authenticated;
grant usage, select on sequence public.support_tickets_ticket_number_seq to authenticated;

drop policy if exists "Customers read own support tickets" on public.support_tickets;
create policy "Customers read own support tickets"
  on public.support_tickets for select to authenticated
  using (customer_id = (select auth.uid()));

drop policy if exists "Staff read all support tickets" on public.support_tickets;
create policy "Staff read all support tickets"
  on public.support_tickets for select to authenticated
  using (exists (
    select 1 from public.staff_roles sr
    where sr.user_id = (select auth.uid()) and sr.role in ('admin', 'employee')
  ));

drop policy if exists "Customers create own support tickets" on public.support_tickets;
create policy "Customers create own support tickets"
  on public.support_tickets for insert to authenticated
  with check (
    customer_id = (select auth.uid())
    and status = 'open'
    and priority = 'normal'
    and (
      order_id is null
      or exists (
        select 1 from public.orders o
        where o.id = support_tickets.order_id
          and o.customer_id = (select auth.uid())
      )
    )
  );

drop policy if exists "Staff update support tickets" on public.support_tickets;
create policy "Staff update support tickets"
  on public.support_tickets for update to authenticated
  using (exists (
    select 1 from public.staff_roles sr
    where sr.user_id = (select auth.uid()) and sr.role in ('admin', 'employee')
  ))
  with check (exists (
    select 1 from public.staff_roles sr
    where sr.user_id = (select auth.uid()) and sr.role in ('admin', 'employee')
  ));

drop policy if exists "Customers read public support messages on own tickets" on public.support_messages;
create policy "Customers read public support messages on own tickets"
  on public.support_messages for select to authenticated
  using (
    is_internal = false
    and exists (
      select 1 from public.support_tickets t
      where t.id = support_messages.ticket_id
        and t.customer_id = (select auth.uid())
    )
  );

drop policy if exists "Staff read all support messages" on public.support_messages;
create policy "Staff read all support messages"
  on public.support_messages for select to authenticated
  using (exists (
    select 1 from public.staff_roles sr
    where sr.user_id = (select auth.uid()) and sr.role in ('admin', 'employee')
  ));

drop policy if exists "Customers reply to own support tickets" on public.support_messages;
create policy "Customers reply to own support tickets"
  on public.support_messages for insert to authenticated
  with check (
    sender_id = (select auth.uid())
    and sender_role = 'customer'
    and is_internal = false
    and exists (
      select 1 from public.support_tickets t
      where t.id = support_messages.ticket_id
        and t.customer_id = (select auth.uid())
        and t.status not in ('resolved', 'closed')
    )
  );

drop policy if exists "Staff reply to support tickets" on public.support_messages;
create policy "Staff reply to support tickets"
  on public.support_messages for insert to authenticated
  with check (
    sender_id = (select auth.uid())
    and sender_role = 'staff'
    and exists (
      select 1 from public.staff_roles sr
      where sr.user_id = (select auth.uid()) and sr.role in ('admin', 'employee')
    )
  );

create or replace function private.touch_support_ticket_on_message()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog
as $$
begin
  update public.support_tickets
  set last_message_at = now(), updated_at = now()
  where id = new.ticket_id;
  return new;
end;
$$;

revoke all on function private.touch_support_ticket_on_message() from public, anon, authenticated;
drop trigger if exists support_message_updates_ticket on public.support_messages;
create trigger support_message_updates_ticket
  after insert on public.support_messages
  for each row execute function private.touch_support_ticket_on_message();

notify pgrst, 'reload schema';
