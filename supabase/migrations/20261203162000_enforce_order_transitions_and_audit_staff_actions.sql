-- Enforce the delivery sequence in the database and audit staff decisions.
create or replace function public.update_order_delivery(
  p_order_id uuid,
  p_new_status text,
  p_tracking_number text default null,
  p_courier_name text default null
)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_role text;
  v_order public.orders%rowtype;
  v_tracking text;
  v_courier text;
begin
  select sr.role into v_role
  from public.staff_roles sr
  where sr.user_id = auth.uid()
    and sr.role in ('admin', 'employee');

  if v_role is null then
    raise exception 'Admin or employee access required';
  end if;

  if p_new_status is null or p_new_status not in ('processing', 'shipped', 'delivered') then
    raise exception 'Invalid delivery status';
  end if;

  v_tracking := nullif(btrim(coalesce(p_tracking_number, '')), '');
  v_courier := nullif(btrim(coalesce(p_courier_name, '')), '');

  if v_tracking is not null and length(v_tracking) > 200 then
    raise exception 'Tracking number is too long';
  end if;
  if v_courier is not null and length(v_courier) > 120 then
    raise exception 'Courier name is too long';
  end if;

  select * into v_order
  from public.orders
  where id = p_order_id
  for update;

  if not found then
    raise exception 'Order not found';
  end if;

  if v_order.order_status = 'confirmed' and p_new_status <> 'processing' then
    raise exception 'Confirmed orders must move to processing first';
  elsif v_order.order_status = 'processing' and p_new_status <> 'shipped' then
    raise exception 'Processing orders must be shipped next';
  elsif v_order.order_status = 'shipped' and p_new_status <> 'delivered' then
    raise exception 'Shipped orders must be marked delivered next';
  elsif v_order.order_status in ('pending_payment', 'cancelled', 'delivered') then
    raise exception 'This order cannot be advanced through the delivery workflow';
  elsif v_order.order_status not in ('confirmed', 'processing', 'shipped') then
    raise exception 'This order cannot be updated';
  end if;

  if p_new_status = 'shipped'
     and coalesce(v_tracking, nullif(btrim(coalesce(v_order.tracking_number, '')), '')) is null then
    raise exception 'Enter a tracking number before shipping';
  end if;
  if p_new_status = 'shipped'
     and coalesce(v_courier, nullif(btrim(coalesce(v_order.courier_name, '')), '')) is null then
    raise exception 'Enter a courier name before shipping';
  end if;

  update public.orders
  set order_status = p_new_status,
      tracking_number = coalesce(v_tracking, tracking_number),
      courier_name = coalesce(v_courier, courier_name),
      shipped_at = case when p_new_status = 'shipped' then coalesce(shipped_at, now()) else shipped_at end,
      delivered_at = case when p_new_status = 'delivered' then coalesce(delivered_at, now()) else delivered_at end,
      updated_at = now()
  where id = p_order_id;

  insert into public.staff_audit_log(actor_id, action, entity_type, entity_id, details)
  values (
    auth.uid(),
    'order_delivery_status_updated',
    'orders',
    p_order_id::text,
    jsonb_build_object(
      'from_status', v_order.order_status,
      'to_status', p_new_status,
      'tracking_number', coalesce(v_tracking, v_order.tracking_number),
      'courier_name', coalesce(v_courier, v_order.courier_name)
    )
  );

  return jsonb_build_object('success', true, 'order_id', p_order_id, 'order_status', p_new_status);
end;
$function$;

create or replace function public.review_cod_order(
  p_order_id uuid,
  p_decision text,
  p_rejection_reason text default null
)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_order public.orders%rowtype;
  v_item record;
  v_reason text := left(nullif(btrim(coalesce(p_rejection_reason, '')), ''), 500);
begin
  if auth.uid() is null or not exists (
    select 1 from public.staff_roles
    where user_id = auth.uid() and role in ('admin', 'employee')
  ) then
    raise exception 'permission denied';
  end if;

  if p_decision is null or p_decision not in ('approve', 'reject') then
    raise exception 'invalid decision';
  end if;

  if p_decision = 'reject' and v_reason is null then
    v_reason := 'Rejected by staff';
  end if;

  select * into v_order
  from public.orders
  where id = p_order_id
  for update;

  if not found
     or v_order.payment_provider <> 'cod'
     or v_order.order_status <> 'pending_payment'
     or v_order.payment_status <> 'pending' then
    raise exception 'order is not awaiting COD approval';
  end if;

  if p_decision = 'approve' then
    update public.orders
    set order_status = 'confirmed',
        cod_approved_by = auth.uid(),
        cod_approved_at = now(),
        updated_at = now()
    where id = p_order_id;
  else
    update public.orders
    set order_status = 'cancelled',
        cod_rejection_reason = v_reason,
        updated_at = now()
    where id = p_order_id;

    for v_item in
      select product_id, quantity from public.order_items where order_id = p_order_id
    loop
      update public.products
      set stock = stock + v_item.quantity, updated_at = now()
      where id::text = v_item.product_id;
    end loop;

    if v_order.coupon_code is not null then
      update public.coupons
      set usage_count = greatest(0, usage_count - 1), updated_at = now()
      where code = v_order.coupon_code;
    end if;
  end if;

  insert into public.staff_audit_log(actor_id, action, entity_type, entity_id, details)
  values (
    auth.uid(),
    case when p_decision = 'approve' then 'cod_order_approved' else 'cod_order_rejected' end,
    'orders',
    p_order_id::text,
    jsonb_build_object(
      'from_status', v_order.order_status,
      'to_status', case when p_decision = 'approve' then 'confirmed' else 'cancelled' end,
      'rejection_reason', case when p_decision = 'reject' then v_reason else null end,
      'total_paise', v_order.total_paise
    )
  );

  return jsonb_build_object('success', true, 'order_id', p_order_id, 'decision', p_decision);
end;
$function$;

create or replace function public.verify_order_payment(
  p_order_id uuid,
  p_payment_reference text default null
)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_order public.orders%rowtype;
  v_reference text := nullif(left(btrim(coalesce(p_payment_reference, '')), 200), '');
begin
  if auth.uid() is null or not exists (
    select 1 from public.staff_roles
    where user_id = auth.uid() and role in ('admin', 'employee')
  ) then
    raise exception 'permission denied';
  end if;

  select * into v_order
  from public.orders
  where id = p_order_id
  for update;

  if not found then
    raise exception 'order not found';
  end if;

  if v_order.payment_provider in ('cod', 'razorpay')
     or v_order.payment_status <> 'pending'
     or v_order.order_status <> 'pending_payment' then
    raise exception 'order is not awaiting manual payment verification';
  end if;

  update public.orders
  set payment_status = 'paid',
      order_status = 'confirmed',
      payment_reference = v_reference,
      payment_verified_at = now(),
      updated_at = now()
  where id = p_order_id;

  insert into public.staff_audit_log(actor_id, action, entity_type, entity_id, details)
  values (
    auth.uid(),
    'manual_order_payment_verified',
    'orders',
    p_order_id::text,
    jsonb_build_object(
      'payment_provider', v_order.payment_provider,
      'payment_reference', v_reference,
      'total_paise', v_order.total_paise,
      'from_payment_status', v_order.payment_status,
      'to_payment_status', 'paid'
    )
  );

  return jsonb_build_object('success', true, 'order_id', p_order_id, 'payment_status', 'paid');
end;
$function$;

revoke all on function public.update_order_delivery(uuid,text,text,text) from public, anon;
grant execute on function public.update_order_delivery(uuid,text,text,text) to authenticated, service_role;
revoke all on function public.review_cod_order(uuid,text,text) from public, anon;
grant execute on function public.review_cod_order(uuid,text,text) to authenticated, service_role;
revoke all on function public.verify_order_payment(uuid,text) from public, anon;
grant execute on function public.verify_order_payment(uuid,text) to authenticated, service_role;
