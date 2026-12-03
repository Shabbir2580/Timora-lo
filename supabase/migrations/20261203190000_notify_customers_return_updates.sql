-- Notify customers when Timora changes a return request decision or confirms a refund.
alter table public.customer_notifications
  drop constraint if exists customer_notifications_notification_type_check;
alter table public.customer_notifications
  add constraint customer_notifications_notification_type_check
  check (notification_type in (
    'order_placed','payment_confirmed','order_confirmed','order_processing','order_shipped',
    'order_delivered','order_cancelled','tracking_updated','price_drop','back_in_stock',
    'support_reply','task_assigned','task_submitted','task_approved','task_changes_requested',
    'return_update'
  ));

create or replace function private.notify_customer_return_status()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_order_code text := upper(left(replace(new.order_id::text, '-', ''), 8));
  v_status_label text := replace(new.status, '_', ' ');
  v_message text;
begin
  if tg_op <> 'UPDATE' or new.status is not distinct from old.status then
    return new;
  end if;

  if new.status = 'refunded' then
    v_message := 'Your refund of ₹' || to_char(new.refund_amount_paise / 100.0, 'FM999999990.00')
      || ' has been marked processed for order #' || v_order_code || '.';
  elsif new.status = 'rejected' then
    v_message := 'Timora has reviewed and declined the return request for order #' || v_order_code
      || '. Open Returns & customer care to review the latest update.';
  else
    v_message := 'Your return request for order #' || v_order_code || ' is now ' || v_status_label || '.';
  end if;

  insert into public.customer_notifications(
    customer_id, notification_type, title, message, href, dedupe_key
  )
  values (
    new.customer_id,
    'return_update',
    case when new.status = 'refunded' then 'Refund processed' else 'Return request updated' end,
    v_message,
    '/returns',
    'return-status:' || new.id::text || ':' || new.status
  )
  on conflict (dedupe_key) do nothing;

  return new;
end;
$$;

revoke all on function private.notify_customer_return_status() from public, anon, authenticated;
drop trigger if exists notify_customer_return_status on public.return_requests;
create trigger notify_customer_return_status
after update of status on public.return_requests
for each row execute function private.notify_customer_return_status();
