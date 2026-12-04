-- Block fulfilment when an order's item snapshots are missing or inconsistent.
-- This is enforced inside the SECURITY DEFINER RPC, not only in the admin UI.

begin;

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
  v_item_count bigint;
  v_item_subtotal bigint;
  v_invalid_item_count bigint;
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

  -- Enforce payment eligibility at the database boundary as well as in the UI.
  if v_order.payment_provider = 'cod' then
    if v_order.cod_approved_at is null then
      raise exception 'COD order must be approved before fulfilment';
    end if;
  elsif v_order.payment_status <> 'paid' then
    raise exception 'Payment must be verified before fulfilment';
  end if;

  -- Validate the immutable purchase snapshot before any fulfilment transition.
  select
    count(*),
    coalesce(sum(oi.line_total_paise), 0),
    count(*) filter (
      where oi.quantity is null
         or oi.quantity < 1
         or oi.unit_price_paise is null
         or oi.unit_price_paise < 0
         or oi.line_total_paise is null
         or oi.line_total_paise <> oi.unit_price_paise * oi.quantity
    )
  into v_item_count, v_item_subtotal, v_invalid_item_count
  from public.order_items oi
  where oi.order_id = p_order_id;

  if v_item_count = 0 then
    raise exception 'Order has no item records; fulfilment is blocked until the order is reviewed';
  end if;

  if v_invalid_item_count > 0 then
    raise exception 'Order contains invalid item quantities or line totals; fulfilment is blocked';
  end if;

  if v_item_subtotal <> coalesce(v_order.subtotal_paise, 0) then
    raise exception 'Order item total does not match its recorded subtotal; fulfilment is blocked';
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
      'courier_name', coalesce(v_courier, v_order.courier_name),
      'item_count', v_item_count,
      'item_subtotal_paise', v_item_subtotal
    )
  );

  return jsonb_build_object('success', true, 'order_id', p_order_id, 'order_status', p_new_status);
end;
$function$;

revoke all on function public.update_order_delivery(uuid,text,text,text) from public, anon;
grant execute on function public.update_order_delivery(uuid,text,text,text) to authenticated, service_role;

commit;
