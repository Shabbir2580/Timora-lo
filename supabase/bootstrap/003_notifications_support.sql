begin;
create schema if not exists private;
revoke all on schema private from public,anon,authenticated;
-- 202610160010_customer_notifications
-- In-app customer notifications for order lifecycle changes.

create table if not exists public.customer_notifications (
  id uuid primary key default gen_random_uuid(),
  customer_id uuid not null references auth.users(id) on delete cascade,
  notification_type text not null check (notification_type in ('order_placed', 'payment_confirmed', 'order_confirmed', 'order_processing', 'order_shipped', 'order_delivered', 'order_cancelled', 'tracking_updated')),
  title text not null,
  message text not null,
  href text not null default '/orders' check (href like '/%'),
  dedupe_key text not null unique,
  read_at timestamptz,
  created_at timestamptz not null default now()
);

create index if not exists customer_notifications_customer_created_idx
on public.customer_notifications(customer_id, created_at desc);

alter table public.customer_notifications enable row level security;
revoke all on public.customer_notifications from anon, authenticated;
grant select on public.customer_notifications to authenticated;
grant update (read_at) on public.customer_notifications to authenticated;

drop policy if exists "Customers read own notifications" on public.customer_notifications;
create policy "Customers read own notifications"
on public.customer_notifications for select to authenticated
using (customer_id = auth.uid());

drop policy if exists "Customers mark own notifications read" on public.customer_notifications;
create policy "Customers mark own notifications read"
on public.customer_notifications for update to authenticated
using (customer_id = auth.uid())
with check (customer_id = auth.uid());

create or replace function public.notify_customer_order_placed()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
  if new.customer_id is not null then
    insert into public.customer_notifications(
      customer_id, notification_type, title, message, href, dedupe_key
    ) values (
      new.customer_id,
      'order_placed',
      'Order received',
      'Your Timora order has been received. Follow its progress in your account.',
      '/orders',
      new.id::text || ':order_placed'
    )
    on conflict (dedupe_key) do nothing;
  end if;
  return new;
end
$function$;

create or replace function public.notify_customer_order_update()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
  if new.customer_id is null then
    return new;
  end if;

  if new.payment_status is distinct from old.payment_status
     and new.payment_status = 'paid' then
    insert into public.customer_notifications(customer_id, notification_type, title, message, href, dedupe_key)
    values (
      new.customer_id, 'payment_confirmed', 'Payment confirmed',
      'Your payment has been confirmed by Timora.', '/orders',
      new.id::text || ':payment_confirmed'
    )
    on conflict (dedupe_key) do nothing;
  end if;

  if new.order_status is distinct from old.order_status then
    if new.order_status = 'confirmed' then
      insert into public.customer_notifications(customer_id, notification_type, title, message, href, dedupe_key)
      values (new.customer_id, 'order_confirmed', 'Order confirmed', 'Your order is confirmed and will move to processing shortly.', '/orders', new.id::text || ':order_confirmed')
      on conflict (dedupe_key) do nothing;
    elsif new.order_status = 'processing' then
      insert into public.customer_notifications(customer_id, notification_type, title, message, href, dedupe_key)
      values (new.customer_id, 'order_processing', 'Order being prepared', 'Your order is being prepared for dispatch.', '/orders', new.id::text || ':order_processing')
      on conflict (dedupe_key) do nothing;
    elsif new.order_status = 'shipped' then
      insert into public.customer_notifications(customer_id, notification_type, title, message, href, dedupe_key)
      values (new.customer_id, 'order_shipped', 'Your order is on its way', 'Your order has been marked as shipped. Check tracking details in Your Orders.', '/orders', new.id::text || ':order_shipped')
      on conflict (dedupe_key) do nothing;
    elsif new.order_status = 'delivered' then
      insert into public.customer_notifications(customer_id, notification_type, title, message, href, dedupe_key)
      values (new.customer_id, 'order_delivered', 'Order delivered', 'Your order is marked as delivered. We hope you love your purchase.', '/orders', new.id::text || ':order_delivered')
      on conflict (dedupe_key) do nothing;
    elsif new.order_status = 'cancelled' then
      insert into public.customer_notifications(customer_id, notification_type, title, message, href, dedupe_key)
      values (new.customer_id, 'order_cancelled', 'Order cancelled', 'Your order has been cancelled. Open Your Orders for the latest details.', '/orders', new.id::text || ':order_cancelled')
      on conflict (dedupe_key) do nothing;
    end if;
  end if;

  if new.tracking_number is distinct from old.tracking_number
     and nullif(trim(coalesce(new.tracking_number, '')), '') is not null then
    insert into public.customer_notifications(customer_id, notification_type, title, message, href, dedupe_key)
    values (
      new.customer_id, 'tracking_updated', 'Tracking details updated',
      'Tracking details are available for your order. Open Your Orders to view them.',
      '/orders', new.id::text || ':tracking:' || new.tracking_number
    )
    on conflict (dedupe_key) do nothing;
  end if;

  return new;
end
$function$;

revoke all on function public.notify_customer_order_placed() from public, anon, authenticated;
revoke all on function public.notify_customer_order_update() from public, anon, authenticated;

drop trigger if exists on_order_insert_notify_customer on public.orders;
create trigger on_order_insert_notify_customer
after insert on public.orders
for each row execute function public.notify_customer_order_placed();

drop trigger if exists on_order_update_notify_customer on public.orders;
create trigger on_order_update_notify_customer
after update of order_status, payment_status, tracking_number on public.orders
for each row execute function public.notify_customer_order_update();

-- 202610160011_product_alert_subscriptions
-- Server-side price-drop and restock subscriptions that create in-app notifications.

alter table public.customer_notifications
  drop constraint if exists customer_notifications_notification_type_check;

alter table public.customer_notifications
  add constraint customer_notifications_notification_type_check
  check (notification_type in (
    'order_placed', 'payment_confirmed', 'order_confirmed', 'order_processing',
    'order_shipped', 'order_delivered', 'order_cancelled', 'tracking_updated',
    'price_drop', 'back_in_stock'
  ));

create table if not exists public.customer_product_alerts (
  id uuid primary key default gen_random_uuid(),
  customer_id uuid not null references auth.users(id) on delete cascade,
  product_id uuid not null references public.products(id) on delete cascade,
  alert_type text not null check (alert_type in ('price_drop', 'back_in_stock')),
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint customer_product_alert_unique unique (customer_id, product_id, alert_type)
);

create index if not exists customer_product_alerts_active_product_idx
on public.customer_product_alerts(product_id, alert_type) where active;

alter table public.customer_product_alerts enable row level security;
revoke all on public.customer_product_alerts from anon, authenticated;
grant select, insert, delete on public.customer_product_alerts to authenticated;
grant update (customer_id, product_id, alert_type, active, updated_at) on public.customer_product_alerts to authenticated;

drop policy if exists "Customers view own product alerts" on public.customer_product_alerts;
create policy "Customers view own product alerts"
on public.customer_product_alerts for select to authenticated
using (customer_id = auth.uid());

drop policy if exists "Customers create own product alerts" on public.customer_product_alerts;
create policy "Customers create own product alerts"
on public.customer_product_alerts for insert to authenticated
with check (customer_id = auth.uid());

drop policy if exists "Customers update own product alerts" on public.customer_product_alerts;
create policy "Customers update own product alerts"
on public.customer_product_alerts for update to authenticated
using (customer_id = auth.uid())
with check (customer_id = auth.uid());

drop policy if exists "Customers delete own product alerts" on public.customer_product_alerts;
create policy "Customers delete own product alerts"
on public.customer_product_alerts for delete to authenticated
using (customer_id = auth.uid());

create or replace function public.notify_product_alert_subscribers()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_alert record;
begin
  if new.price < old.price then
    for v_alert in
      select a.customer_id
        from public.customer_product_alerts a
       where a.product_id = new.id
         and a.alert_type = 'price_drop'
         and a.active
    loop
      insert into public.customer_notifications(
        customer_id, notification_type, title, message, href, dedupe_key
      ) values (
        v_alert.customer_id,
        'price_drop',
        'Price drop: ' || new.name,
        'A product on your Timora watchlist is now cheaper. Check the latest price.',
        '/product/' || new.slug,
        gen_random_uuid()::text
      );
      update public.customer_product_alerts
         set active = false, updated_at = now()
       where customer_id = v_alert.customer_id
         and product_id = new.id
         and alert_type = 'price_drop';
    end loop;
  end if;

  if old.stock <= 0 and new.stock > 0 then
    for v_alert in
      select a.customer_id
        from public.customer_product_alerts a
       where a.product_id = new.id
         and a.alert_type = 'back_in_stock'
         and a.active
    loop
      insert into public.customer_notifications(
        customer_id, notification_type, title, message, href, dedupe_key
      ) values (
        v_alert.customer_id,
        'back_in_stock',
        'Back in stock: ' || new.name,
        'A product on your Timora watchlist is available again.',
        '/product/' || new.slug,
        gen_random_uuid()::text
      );
      update public.customer_product_alerts
         set active = false, updated_at = now()
       where customer_id = v_alert.customer_id
         and product_id = new.id
         and alert_type = 'back_in_stock';
    end loop;
  end if;

  return new;
end
$function$;

revoke all on function public.notify_product_alert_subscribers() from public, anon, authenticated;

drop trigger if exists on_product_update_notify_alert_subscribers on public.products;
create trigger on_product_update_notify_alert_subscribers
after update of price, stock on public.products
for each row execute function public.notify_product_alert_subscribers();

-- 20261203141105_add_customer_support_ticket_workflow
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

-- 20261203141258_reopen_support_ticket_on_customer_reply
create or replace function private.touch_support_ticket_on_message()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog
as $$
begin
  update public.support_tickets
  set last_message_at = now(),
      updated_at = now(),
      status = case
        when new.sender_role = 'customer' and status = 'waiting_customer' then 'open'
        else status
      end
  where id = new.ticket_id;
  return new;
end;
$$;

revoke all on function private.touch_support_ticket_on_message() from public, anon, authenticated;

-- 20261203141320_combine_support_ticket_access_policies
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

-- 20261203170000_notify_customers_of_support_replies
-- Notify customers in-app when staff sends a public support reply.
alter table public.customer_notifications
  drop constraint if exists customer_notifications_notification_type_check;

alter table public.customer_notifications
  add constraint customer_notifications_notification_type_check
  check (notification_type = any (array[
    'order_placed','payment_confirmed','order_confirmed','order_processing',
    'order_shipped','order_delivered','order_cancelled','tracking_updated',
    'price_drop','back_in_stock','support_reply'
  ]));

create or replace function private.notify_customer_of_support_reply()
returns trigger
language plpgsql
security definer
set search_path to 'pg_catalog'
as $function$
declare
  v_customer_id uuid;
  v_ticket_number bigint;
  v_subject text;
  v_excerpt text;
begin
  if new.sender_role <> 'staff' or new.is_internal then
    return new;
  end if;

  select t.customer_id, t.ticket_number, t.subject
    into v_customer_id, v_ticket_number, v_subject
  from public.support_tickets t
  where t.id = new.ticket_id;

  if v_customer_id is null then
    return new;
  end if;

  v_excerpt := left(regexp_replace(coalesce(new.body, ''), '[[:space:]]+', ' ', 'g'), 140);

  insert into public.customer_notifications (
    customer_id, notification_type, title, message, href, dedupe_key
  ) values (
    v_customer_id,
    'support_reply',
    'Support team replied',
    'Ticket #' || v_ticket_number::text || ': ' || coalesce(nullif(v_excerpt, ''), 'You have a new reply from our support team.'),
    '/support',
    'support-reply:' || new.id::text
  )
  on conflict (dedupe_key) do nothing;

  return new;
end;
$function$;

revoke all on function private.notify_customer_of_support_reply() from public, anon, authenticated;

drop trigger if exists notify_customer_support_reply on public.support_messages;
create trigger notify_customer_support_reply
after insert on public.support_messages
for each row execute function private.notify_customer_of_support_reply();

revoke all on public.customer_notifications,public.customer_product_alerts,public.support_tickets,public.support_messages from public,anon;
revoke update on public.support_tickets from authenticated;
grant update(status,priority,updated_at) on public.support_tickets to authenticated;
commit;