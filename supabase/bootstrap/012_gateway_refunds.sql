begin;
alter table public.return_requests add column if not exists refund_idempotency_key text, add column if not exists refund_gateway_updated_at timestamptz;
alter table public.return_requests add constraint gateway_refund_id_format check(refund_gateway_refund_id is null or refund_gateway_refund_id ~ '^rfnd_[A-Za-z0-9]+$');
create unique index return_refund_key_unique on public.return_requests(refund_idempotency_key) where refund_idempotency_key is not null;
create unique index return_gateway_id_unique on public.return_requests(refund_gateway_refund_id) where refund_gateway_refund_id is not null;
-- Prevent multiple return requests from refunding more than the original paid order.
-- Serialize refunds on the parent order row to close concurrent partial-refund races.

create or replace function public.timora_guard_return_request_lifecycle()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_order_total bigint;
  v_payment_status text;
  v_payment_provider text;
  v_other_reserved bigint := 0;
  v_allowed boolean := false;
  v_is_service_role boolean := coalesce(auth.jwt()->>'role','') = 'service_role';
begin
  if tg_op = 'INSERT' then
    if new.status is distinct from 'requested' then raise exception 'new return requests must start as requested'; end if;
    if new.refund_amount_paise is not null or new.refund_reference is not null
       or new.refunded_at is not null or new.refunded_by is not null
       or new.refund_idempotency_key is not null or new.refund_requested_amount_paise is not null
       or new.refund_gateway_refund_id is not null or new.refund_gateway_status is not null then
      raise exception 'refund details cannot be set when a request is created';
    end if;
    new.updated_at := now();
    return new;
  end if;

  if not v_is_service_role and (
    auth.uid() is null or not exists (
      select 1 from public.staff_roles sr where sr.user_id = auth.uid() and sr.role = 'admin'
    )
  ) then raise exception 'only an administrator can change a return request'; end if;

  if new.order_id is distinct from old.order_id or new.customer_id is distinct from old.customer_id
     or new.reason is distinct from old.reason or new.customer_note is distinct from old.customer_note
     or new.created_at is distinct from old.created_at then
    raise exception 'return request details and ownership cannot be changed';
  end if;

  if old.refund_gateway_status='pending' and new.status='closed' then raise exception 'Pending gateway refund must be reconciled before closing'; end if;
  if new.status is distinct from old.status then
    v_allowed := case old.status
      when 'requested' then new.status in ('under_review','rejected')
      when 'under_review' then new.status in ('approved','rejected')
      when 'approved' then new.status in ('pickup_scheduled','received','refund_pending','closed')
      when 'pickup_scheduled' then new.status in ('received','closed')
      when 'received' then new.status in ('refund_pending','closed')
      when 'refund_pending' then new.status in ('refunded','closed')
      when 'refunded' then new.status = 'closed'
      when 'rejected' then new.status = 'closed'
      when 'closed' then false
      else false
    end;
    if not v_allowed then raise exception 'invalid return status transition: % -> %', old.status, new.status; end if;
  end if;

  if old.refunded_at is not null and (
    new.refund_amount_paise is distinct from old.refund_amount_paise
    or new.refund_reference is distinct from old.refund_reference
    or new.refunded_at is distinct from old.refunded_at
    or new.refunded_by is distinct from old.refunded_by
    or new.refund_gateway_refund_id is distinct from old.refund_gateway_refund_id
    or new.refund_gateway_status is distinct from old.refund_gateway_status
  ) then raise exception 'confirmed refund details cannot be changed'; end if;

  if new.status <> 'refunded' and new.refund_amount_paise is distinct from old.refund_amount_paise then
    raise exception 'refund amount can only be recorded when confirming a refund';
  end if;

  if new.refund_amount_paise is not null then
    if new.refund_amount_paise <= 0 then raise exception 'refund amount must be greater than zero'; end if;
    -- Lock the order before summing other refunds. Every refund path locks this
    -- same row, preventing two separate requests from racing past the limit.
    select o.total_paise, o.payment_status, o.payment_provider
      into v_order_total, v_payment_status, v_payment_provider
      from public.orders o
     where o.id = new.order_id and o.customer_id = new.customer_id
     for update;
    if not found then raise exception 'return order not found'; end if;
    if new.refund_amount_paise > v_order_total then raise exception 'refund amount cannot exceed the order total'; end if;
  end if;

  if new.status = 'refunded' then
    if new.refund_amount_paise is null or new.refund_reference is null or btrim(new.refund_reference) = '' then
      raise exception 'confirmed refund amount and payment-provider or transfer reference are required';
    end if;
    if v_payment_status is distinct from 'paid' then raise exception 'an unpaid order cannot be marked refunded'; end if;
    if v_payment_provider = 'razorpay' and (
      new.refund_gateway_status is distinct from 'processed'
      or new.refund_gateway_refund_id is null
      or new.refund_reference is distinct from new.refund_gateway_refund_id
      or new.refund_requested_amount_paise is distinct from new.refund_amount_paise
    ) then raise exception 'Razorpay refunds must be processed and confirmed by the gateway before marking refunded'; end if;

    select coalesce(sum(
      case
        when rr.refunded_at is not null then coalesce(rr.refund_amount_paise, 0)
        when rr.refund_gateway_status = 'pending'
          then coalesce(rr.refund_requested_amount_paise, 0)
        else 0
      end
    ), 0)
      into v_other_reserved
      from public.return_requests rr
     where rr.order_id = new.order_id and rr.id <> new.id;

    if v_other_reserved + new.refund_amount_paise > v_order_total then
      raise exception 'total refunds and pending refund attempts cannot exceed the original order total';
    end if;

    if old.status <> 'refunded' then
      new.refunded_at := now();
      new.refunded_by := coalesce(auth.uid(), new.refunded_by);
    end if;
  elsif new.refund_reference is distinct from old.refund_reference
     or new.refunded_at is distinct from old.refunded_at
     or new.refunded_by is distinct from old.refunded_by then
    raise exception 'refund confirmation fields may only be set when marking refunded';
  end if;

  new.updated_at := now();
  return new;
end;
$$;


-- Reconcile Razorpay refund lifecycle webhooks and permit safe retries after a
-- gateway-confirmed failure. Each new attempt gets a fresh idempotency key and receipt.
create or replace function public.begin_razorpay_return_refund(
  p_return_request_id uuid,
  p_amount_paise bigint
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor uuid := auth.uid();
  v_return public.return_requests%rowtype;
  v_payment_id text;
  v_total bigint;
  v_provider text;
  v_payment_status text;
  v_key text;
  v_other_reserved bigint := 0;
  v_is_retry boolean := false;
begin
  if v_actor is null or not exists (
    select 1 from public.staff_roles sr
    where sr.user_id = v_actor and sr.role = 'admin'
  ) then raise exception 'permission denied'; end if;
  if p_return_request_id is null or p_amount_paise is null or p_amount_paise <= 0 then
    raise exception 'a valid return request and positive refund amount are required';
  end if;

  select * into v_return from public.return_requests
   where id = p_return_request_id for update;
  if not found then raise exception 'return request not found'; end if;
  if v_return.status <> 'refund_pending' then raise exception 'return request must be in refund_pending status'; end if;

  select o.payment_reference, o.total_paise, o.payment_provider, o.payment_status
    into v_payment_id, v_total, v_provider, v_payment_status
    from public.orders o
   where o.id = v_return.order_id and o.customer_id = v_return.customer_id
   for update;
  if not found then raise exception 'associated order not found'; end if;
  if v_provider <> 'razorpay' or v_payment_status <> 'paid'
     or v_payment_id is null or v_payment_id !~ '^pay_[A-Za-z0-9]+$' then
    raise exception 'this order does not have a verified Razorpay payment';
  end if;
  if p_amount_paise > v_total then raise exception 'refund amount cannot exceed the order total'; end if;

  select coalesce(sum(
    case
      when rr.refunded_at is not null then coalesce(rr.refund_amount_paise, 0)
      when rr.refund_gateway_status = 'pending'
        then coalesce(rr.refund_requested_amount_paise, 0)
      else 0
    end
  ), 0)
    into v_other_reserved
    from public.return_requests rr
   where rr.order_id = v_return.order_id and rr.id <> v_return.id;
  if v_other_reserved + p_amount_paise > v_total then
    raise exception 'total refunds and pending refund attempts cannot exceed the original order total';
  end if;

  if v_return.refund_idempotency_key is not null and v_return.refund_gateway_status <> 'failed' then
    if v_return.refund_requested_amount_paise <> p_amount_paise then
      raise exception 'a refund attempt already exists for a different amount; reconcile it before changing the amount';
    end if;
    if v_return.refund_gateway_status = 'processed' then raise exception 'this refund has already been processed'; end if;
    v_key := v_return.refund_idempotency_key;
  else
    v_is_retry := v_return.refund_idempotency_key is not null;
    v_key := gen_random_uuid()::text;
    update public.return_requests
       set refund_idempotency_key = v_key,
           refund_requested_amount_paise = p_amount_paise,
           refund_gateway_refund_id = null,
           refund_gateway_status = 'pending',
           refund_gateway_updated_at = now()
     where id = p_return_request_id;
    insert into public.staff_audit_log(actor_id, action, entity_type, entity_id, details)
    values (
      v_actor,
      case when v_is_retry then 'razorpay_return_refund_retried' else 'razorpay_return_refund_started' end,
      'return_requests',
      p_return_request_id::text,
      jsonb_build_object(
        'order_id', v_return.order_id,
        'amount_paise', p_amount_paise,
        'previous_refund_id', v_return.refund_gateway_refund_id,
        'previous_amount_paise', v_return.refund_requested_amount_paise,
        'new_idempotency_key', v_key
      )
    );
  end if;

  return jsonb_build_object(
    'success', true,
    'idempotency_key', v_key,
    'payment_id', v_payment_id,
    'amount_paise', p_amount_paise,
    'existing_refund_id', case when v_return.refund_gateway_status = 'failed' then null else v_return.refund_gateway_refund_id end
  );
end;
$$;


create or replace function public.complete_razorpay_return_refund(
  p_return_request_id uuid,
  p_refund_id text,
  p_amount_paise bigint,
  p_gateway_status text,
  p_payment_id text,
  p_idempotency_key text,
  p_actor_id uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_return public.return_requests%rowtype;
  v_order_payment_id text;
  v_order_provider text;
  v_order_payment_status text;
  v_new_status text;
begin
  if coalesce(auth.jwt()->>'role','') <> 'service_role' then
    raise exception 'server-side refund reconciliation required';
  end if;
  if p_actor_id is not null and not exists (
    select 1 from public.staff_roles sr where sr.user_id = p_actor_id and sr.role = 'admin'
  ) then raise exception 'administrator identity is invalid'; end if;
  if p_return_request_id is null or p_refund_id is null or p_refund_id !~ '^rfnd_[A-Za-z0-9]+$'
     or p_amount_paise is null or p_amount_paise <= 0
     or p_payment_id is null or p_payment_id !~ '^pay_[A-Za-z0-9]+$'
     or p_idempotency_key is null or p_idempotency_key !~ '^[A-Za-z0-9_-]{10,64}$'
     or p_gateway_status is null or p_gateway_status not in ('pending','processed','failed') then
    raise exception 'invalid Razorpay refund response';
  end if;

  select * into v_return from public.return_requests
   where id = p_return_request_id for update;
  if not found then raise exception 'return request not found'; end if;
  if v_return.refund_idempotency_key is distinct from p_idempotency_key
     or v_return.refund_requested_amount_paise is distinct from p_amount_paise then
    raise exception 'refund response does not match the active refund attempt';
  end if;

  select o.payment_reference, o.payment_provider, o.payment_status
    into v_order_payment_id, v_order_provider, v_order_payment_status
    from public.orders o
   where o.id = v_return.order_id and o.customer_id = v_return.customer_id;
  if not found or v_order_provider <> 'razorpay'
     or v_order_payment_status <> 'paid' or v_order_payment_id is distinct from p_payment_id then
    raise exception 'refund payment does not match the verified Timora order';
  end if;

  -- Webhook and synchronous API responses can arrive in either order.
  if v_return.refund_gateway_refund_id = p_refund_id
     and v_return.refund_gateway_status = p_gateway_status then
    return jsonb_build_object('success', true, 'already_processed', true, 'status', v_return.status, 'refund_id', p_refund_id);
  end if;
  if v_return.status = 'refunded'
     and v_return.refund_gateway_refund_id = p_refund_id then
    return jsonb_build_object('success', true, 'already_processed', true, 'status', 'refunded', 'refund_id', p_refund_id);
  end if;
  -- Gateway terminal states must never regress because webhooks may arrive out of order.
  if v_return.refund_gateway_status = 'failed' and p_gateway_status <> 'failed' then
    return jsonb_build_object('success', true, 'already_processed', true, 'status', 'refund_pending', 'refund_gateway_status', 'failed', 'refund_id', p_refund_id);
  end if;
  if v_return.refund_gateway_status = 'processed' then
    return jsonb_build_object('success', true, 'already_processed', true, 'status', 'refunded', 'refund_id', p_refund_id);
  end if;
  if v_return.status <> 'refund_pending' then
    raise exception 'return request is not awaiting a gateway refund';
  end if;
  if v_return.refund_gateway_refund_id is not null
     and v_return.refund_gateway_refund_id <> p_refund_id then
    raise exception 'Razorpay returned a different refund ID for the active attempt';
  end if;

  v_new_status := case when p_gateway_status = 'processed' then 'refunded' else 'refund_pending' end;
  update public.return_requests
     set refund_gateway_refund_id = p_refund_id,
         refund_gateway_status = p_gateway_status,
         refund_gateway_updated_at = now(),
         status = v_new_status,
         refund_amount_paise = case when p_gateway_status = 'processed' then p_amount_paise else refund_amount_paise end,
         refund_reference = case when p_gateway_status = 'processed' then p_refund_id else refund_reference end,
         refunded_by = case when p_gateway_status = 'processed' then coalesce(p_actor_id, refunded_by) else refunded_by end
   where id = p_return_request_id;

  insert into public.staff_audit_log(actor_id, action, entity_type, entity_id, details)
  values (
    p_actor_id,
    'razorpay_return_refund_reconciled',
    'return_requests',
    p_return_request_id::text,
    jsonb_build_object(
      'refund_id', p_refund_id,
      'amount_paise', p_amount_paise,
      'gateway_status', p_gateway_status,
      'source', case when p_actor_id is null then 'razorpay_webhook' else 'admin_refund_api' end
    )
  );

  return jsonb_build_object('success', true, 'status', v_new_status, 'refund_id', p_refund_id);
end;
$$;

revoke all on function public.complete_razorpay_return_refund(uuid,text,bigint,text,text,text,uuid) from public, anon, authenticated;
grant execute on function public.complete_razorpay_return_refund(uuid,text,bigint,text,text,text,uuid) to service_role;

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

alter function public.begin_razorpay_return_refund(uuid,bigint) set schema private;
revoke all on function private.begin_razorpay_return_refund(uuid,bigint) from public,anon,authenticated;
grant execute on function private.begin_razorpay_return_refund(uuid,bigint) to authenticated;
create function public.begin_razorpay_return_refund(p_return_request_id uuid,p_amount_paise bigint) returns jsonb language sql security invoker set search_path='' as $$select private.begin_razorpay_return_refund(p_return_request_id,p_amount_paise)$$;
revoke all on function public.begin_razorpay_return_refund(uuid,bigint) from public,anon;
grant execute on function public.begin_razorpay_return_refund(uuid,bigint) to authenticated;
revoke all on function public.timora_guard_return_request_lifecycle() from public,anon,authenticated;
create policy checkout_control_deny_clients on private.checkout_control for all to authenticated using(false) with check(false);
commit;