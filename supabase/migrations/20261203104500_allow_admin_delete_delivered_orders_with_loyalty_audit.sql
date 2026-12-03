-- Allow admins to directly delete delivered test orders while preserving an audit snapshot.
-- Order-linked loyalty entries are removed from the live ledger (reversing their points),
-- and their full rows are retained in staff_audit_log for audit/recovery.
-- Return-requested orders remain protected.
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
  v_loyalty_entries jsonb := '[]'::jsonb;
begin
  if auth.uid() is null or not exists (
    select 1 from public.staff_roles sr
    where sr.user_id = auth.uid() and sr.role = 'admin'
  ) then
    raise exception 'Only an administrator can delete orders.';
  end if;

  select * into v_order from public.orders where id = p_order_id for update;
  if not found then raise exception 'Order not found.'; end if;

  if v_order.order_status = 'delivered' then
    if exists (select 1 from public.return_requests r where r.order_id = p_order_id) then
      raise exception 'This delivered order has a return request. Resolve or retain the return record before deleting the order.';
    end if;

    select coalesce(jsonb_agg(to_jsonb(oi)), '[]'::jsonb)
      into v_items from public.order_items oi where oi.order_id = p_order_id;
    select coalesce(jsonb_agg(to_jsonb(l)), '[]'::jsonb)
      into v_loyalty_entries from public.loyalty_points_ledger l where l.order_id = p_order_id;

    insert into public.staff_audit_log(actor_id, action, entity_type, entity_id, details)
    values (auth.uid(), 'delivered_order_deleted', 'orders', p_order_id::text,
      jsonb_build_object(
        'order', to_jsonb(v_order),
        'order_items', v_items,
        'loyalty_points_ledger', v_loyalty_entries,
        'loyalty_entries_removed', jsonb_array_length(v_loyalty_entries),
        'reason', 'Admin-requested delivered order cleanup'
      ));

    delete from public.loyalty_points_ledger where order_id = p_order_id;
  elsif v_order.order_status = 'pending_payment' then
    if v_order.payment_status <> 'pending' or v_order.payment_provider = 'razorpay' then
      raise exception 'Only unpaid non-Razorpay pending orders can be deleted.';
    end if;
    update public.products p set stock = p.stock + oi.quantity, updated_at = now()
    from public.order_items oi
    where oi.order_id = p_order_id and oi.product_id is not null
      and p.id::text = oi.product_id::text;
    if v_order.coupon_code is not null then
      update public.coupons set usage_count = greatest(0, usage_count - 1), updated_at = now()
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
  return jsonb_build_object('success', true, 'order_id', p_order_id,
    'loyalty_entries_removed', jsonb_array_length(v_loyalty_entries));
end;
$function$;
commit;
