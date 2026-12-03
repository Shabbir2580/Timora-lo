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
