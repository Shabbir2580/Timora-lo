-- COD requests need a staff approval window; do not expire them with the
-- short unpaid UPI/WhatsApp checkout timeout.
create or replace function public.expire_stale_pending_orders()
returns integer
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_order public.orders%rowtype;
  v_item record;
  v_count integer := 0;
begin
  if auth.uid() is not null and not exists (
    select 1 from public.staff_roles
    where user_id = auth.uid() and role in ('admin', 'employee')
  ) then
    raise exception 'permission denied';
  end if;

  for v_order in
    select *
    from public.orders
    where order_status = 'pending_payment'
      and payment_status = 'pending'
      and (
        (
          payment_provider = 'cod'
          and created_at < now() - interval '24 hours'
        )
        or (
          coalesce(payment_provider, '') not in ('razorpay', 'cod')
          and created_at < now() - interval '30 minutes'
        )
      )
    for update skip locked
  loop
    update public.orders
    set order_status = 'cancelled', updated_at = now()
    where id = v_order.id;

    for v_item in
      select product_id, quantity
      from public.order_items
      where order_id = v_order.id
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

    v_count := v_count + 1;
  end loop;

  return v_count;
end;
$function$;

revoke all on function public.expire_stale_pending_orders() from public, anon;
grant execute on function public.expire_stale_pending_orders() to authenticated, service_role;
