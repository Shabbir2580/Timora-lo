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
