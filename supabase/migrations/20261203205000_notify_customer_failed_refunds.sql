create or replace function private.notify_customer_return_status()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_order_code text := upper(left(replace(new.order_id::text, '-', ''), 8));
  v_status_label text := replace(new.status, '_', ' ');
  v_title text;
  v_message text;
  v_dedupe_key text;
begin
  if tg_op <> 'UPDATE' then return new; end if;
  if new.status is not distinct from old.status
     and new.refund_gateway_status is not distinct from old.refund_gateway_status then
    return new;
  end if;

  if new.status is not distinct from old.status
     and new.status = 'refund_pending'
     and new.refund_gateway_status = 'failed'
     and old.refund_gateway_status is distinct from 'failed' then
    v_title := 'Refund attempt needs attention';
    v_message := 'The payment provider could not complete the refund attempt for order #' || v_order_code
      || '. Timora has been notified and will review the next step. This is not a refund confirmation.';
    v_dedupe_key := 'return-refund-failed:' || new.id::text || ':' || coalesce(new.refund_gateway_refund_id, new.refund_idempotency_key, 'unknown');
  elsif new.status is distinct from old.status then
    if new.status = 'refunded' then
      v_title := 'Refund processed';
      v_message := 'Your refund of ₹' || to_char(new.refund_amount_paise / 100.0, 'FM999999990.00')
        || ' has been marked processed for order #' || v_order_code || '.';
    elsif new.status = 'rejected' then
      v_title := 'Return request updated';
      v_message := 'Timora has reviewed and declined the return request for order #' || v_order_code
        || '. Open Returns & customer care to review the latest update.';
    else
      v_title := 'Return request updated';
      v_message := 'Your return request for order #' || v_order_code || ' is now ' || v_status_label || '.';
    end if;
    v_dedupe_key := 'return-status:' || new.id::text || ':' || new.status;
  else
    return new;
  end if;

  insert into public.customer_notifications(
    customer_id, notification_type, title, message, href, dedupe_key
  )
  values (
    new.customer_id,
    'return_update',
    v_title,
    v_message,
    '/returns',
    v_dedupe_key
  )
  on conflict (dedupe_key) do nothing;

  return new;
end;
$$;

revoke all on function private.notify_customer_return_status() from public, anon, authenticated;
drop trigger if exists notify_customer_return_status on public.return_requests;
create trigger notify_customer_return_status
after update of status, refund_gateway_status on public.return_requests
for each row execute function private.notify_customer_return_status();
