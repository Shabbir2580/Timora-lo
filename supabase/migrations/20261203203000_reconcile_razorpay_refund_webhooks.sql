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
      when rr.status = 'refunded' then coalesce(rr.refund_amount_paise, 0)
      when rr.status = 'refund_pending' and rr.refund_gateway_status = 'pending'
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

drop function if exists public.complete_razorpay_return_refund(uuid,text,bigint,text,uuid);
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
  if v_return.status = 'refunded'
     and v_return.refund_gateway_refund_id = p_refund_id
     and p_gateway_status in ('pending','processed','failed') then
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

revoke all on function public.begin_razorpay_return_refund(uuid,bigint) from public, anon;
grant execute on function public.begin_razorpay_return_refund(uuid,bigint) to authenticated;
revoke all on function public.complete_razorpay_return_refund(uuid,text,bigint,text,text,text,uuid) from public, anon, authenticated;
grant execute on function public.complete_razorpay_return_refund(uuid,text,bigint,text,text,text,uuid) to service_role;
