-- Admin recovery and cleanup for delivered orders.
-- Deletions retain a full order + item snapshot in staff_audit_log.
-- Reopening updates the customer-facing order status without changing payment or stock.
begin;

create or replace function public.admin_delete_order(p_order_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_order public.orders%rowtype;
  v_items jsonb := '[]'::jsonb;
begin
  if auth.uid() is null or not exists (
    select 1 from public.staff_roles sr
    where sr.user_id = auth.uid() and sr.role = 'admin'
  ) then
    raise exception 'Only an administrator can delete orders.';
  end if;

  select * into v_order
  from public.orders
  where id = p_order_id
  for update;

  if not found then
    raise exception 'Order not found.';
  end if;

  if v_order.order_status = 'delivered' then
    select coalesce(jsonb_agg(to_jsonb(oi)), '[]'::jsonb)
      into v_items
      from public.order_items oi
     where oi.order_id = p_order_id;

    insert into public.staff_audit_log(actor_id, action, entity_type, entity_id, details)
    values (
      auth.uid(),
      'delivered_order_deleted',
      'orders',
      p_order_id::text,
      jsonb_build_object('order', to_jsonb(v_order), 'order_items', v_items, 'reason', 'Admin-requested delivered order cleanup')
    );
  elsif v_order.order_status = 'pending_payment' then
    if v_order.payment_status <> 'pending' or v_order.payment_provider = 'razorpay' then
      raise exception 'Only unpaid non-Razorpay pending orders can be deleted.';
    end if;

    update public.products p
       set stock = p.stock + oi.quantity, updated_at = now()
      from public.order_items oi
     where oi.order_id = p_order_id
       and oi.product_id is not null
       and p.id::text = oi.product_id::text;

    if v_order.coupon_code is not null then
      update public.coupons
         set usage_count = greatest(0, usage_count - 1), updated_at = now()
       where code = v_order.coupon_code;
    end if;
  elsif v_order.order_status = 'cancelled' then
    if v_order.payment_status = 'paid' or v_order.payment_provider = 'razorpay' then
      raise exception 'Paid or Razorpay orders cannot be deleted through this cleanup action.';
    end if;
  else
    raise exception 'Only delivered, unpaid pending, or unpaid cancelled orders can be deleted.';
  end if;

  delete from public.order_items where order_id = p_order_id;
  delete from public.orders where id = p_order_id;

  return jsonb_build_object('success', true, 'order_id', p_order_id);
end;
$function$;

create or replace function public.admin_reopen_delivered_order(
  p_order_id uuid,
  p_target_status text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_order public.orders%rowtype;
begin
  if auth.uid() is null or not exists (
    select 1 from public.staff_roles sr
    where sr.user_id = auth.uid() and sr.role = 'admin'
  ) then
    raise exception 'Only an administrator can reopen a delivered order.';
  end if;

  if p_target_status not in ('confirmed', 'processing', 'shipped') then
    raise exception 'Choose confirmed, processing, or shipped as the target status.';
  end if;

  select * into v_order
    from public.orders
   where id = p_order_id
   for update;

  if not found then
    raise exception 'Order not found.';
  end if;

  if v_order.order_status <> 'delivered' then
    raise exception 'Only delivered orders can be reopened with this action.';
  end if;

  if p_target_status = 'shipped'
     and (nullif(btrim(coalesce(v_order.tracking_number, '')), '') is null
       or nullif(btrim(coalesce(v_order.courier_name, '')), '') is null) then
    raise exception 'A courier name and tracking number are required to reopen directly as shipped.';
  end if;

  insert into public.staff_audit_log(actor_id, action, entity_type, entity_id, details)
  values (
    auth.uid(),
    'delivered_order_reopened',
    'orders',
    p_order_id::text,
    jsonb_build_object(
      'from_status', v_order.order_status,
      'to_status', p_target_status,
      'payment_status', v_order.payment_status,
      'tracking_number', v_order.tracking_number,
      'courier_name', v_order.courier_name
    )
  );

  update public.orders
     set order_status = p_target_status,
         shipped_at = case
           when p_target_status = 'shipped' then coalesce(shipped_at, now())
           else null
         end,
         delivered_at = null,
         updated_at = now()
   where id = p_order_id;

  return jsonb_build_object(
    'success', true,
    'order_id', p_order_id,
    'order_status', p_target_status
  );
end;
$function$;

revoke all on function public.admin_delete_order(uuid) from public, anon;
grant execute on function public.admin_delete_order(uuid) to authenticated;
revoke all on function public.admin_reopen_delivered_order(uuid, text) from public, anon;
grant execute on function public.admin_reopen_delivered_order(uuid, text) to authenticated;

commit;
