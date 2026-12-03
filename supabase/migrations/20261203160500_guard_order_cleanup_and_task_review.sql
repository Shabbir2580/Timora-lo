-- Prevent cleanup from deleting delivered but unpaid COD receivables.
-- Preserve order attribution rows in the deletion audit snapshot before FK cascade.
create or replace function public.admin_delete_order(p_order_id uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_order public.orders%rowtype;
  v_items jsonb := '[]'::jsonb;
  v_loyalty_entries jsonb := '[]'::jsonb;
  v_attributions jsonb := '[]'::jsonb;
begin
  if auth.uid() is null or not exists (
    select 1 from public.staff_roles sr
    where sr.user_id = auth.uid() and sr.role = 'admin'
  ) then
    raise exception 'Only an administrator can delete orders.';
  end if;

  select * into v_order
  from public.orders where id = p_order_id for update;
  if not found then
    raise exception 'Order not found.';
  end if;

  if v_order.order_status = 'delivered' then
    if v_order.payment_status <> 'paid' then
      raise exception 'Delivered orders with unpaid or unsettled payments cannot be deleted. Resolve payment collection first.';
    end if;
    if exists (select 1 from public.return_requests r where r.order_id = p_order_id) then
      raise exception 'This delivered order has a return request. Resolve or retain the return record before deleting the order.';
    end if;

    select coalesce(jsonb_agg(to_jsonb(oi)), '[]'::jsonb)
      into v_items from public.order_items oi where oi.order_id = p_order_id;
    select coalesce(jsonb_agg(to_jsonb(l)), '[]'::jsonb)
      into v_loyalty_entries from public.loyalty_points_ledger l where l.order_id = p_order_id;
    select coalesce(jsonb_agg(to_jsonb(a)), '[]'::jsonb)
      into v_attributions from public.order_ad_attributions a where a.order_id = p_order_id;

    insert into public.staff_audit_log(actor_id, action, entity_type, entity_id, details)
    values (
      auth.uid(), 'delivered_order_deleted', 'orders', p_order_id::text,
      jsonb_build_object(
        'order', to_jsonb(v_order),
        'order_items', v_items,
        'loyalty_points_ledger', v_loyalty_entries,
        'order_ad_attributions', v_attributions,
        'loyalty_entries_removed', jsonb_array_length(v_loyalty_entries),
        'reason', 'Admin-requested delivered order cleanup'
      )
    );

    delete from public.loyalty_points_ledger where order_id = p_order_id;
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

  return jsonb_build_object(
    'success', true,
    'order_id', p_order_id,
    'loyalty_entries_removed', jsonb_array_length(v_loyalty_entries)
  );
end;
$function$;

create or replace function public.review_employee_task(
  p_task_id uuid,
  p_decision text,
  p_review_note text default null
)
returns public.employee_tasks
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_task public.employee_tasks%rowtype;
  v_status text;
  v_note text := nullif(trim(coalesce(p_review_note, '')), '');
begin
  if auth.uid() is null or not exists (
    select 1 from public.staff_roles sr
    where sr.user_id = auth.uid() and sr.role = 'admin'
  ) then
    raise exception 'Only administrators can review submitted work.';
  end if;

  if p_decision is null or p_decision not in ('approve', 'request_changes') then
    raise exception 'Invalid review decision.';
  end if;

  if p_decision = 'request_changes' and v_note is null then
    raise exception 'Add a short note explaining what the employee should change.';
  end if;

  v_status := case when p_decision = 'approve' then 'done' else 'needs_changes' end;

  update public.employee_tasks t
  set status = v_status,
      reviewed_at = now(),
      reviewed_by = auth.uid(),
      review_note = v_note,
      updated_at = now()
  where t.id = p_task_id
    and t.status = 'submitted'
  returning t.* into v_task;

  if not found then
    raise exception 'This task is not waiting for approval. Refresh the page and try again.';
  end if;

  return v_task;
end;
$function$;

revoke all on function public.admin_delete_order(uuid) from public, anon;
grant execute on function public.admin_delete_order(uuid) to authenticated, service_role;
revoke all on function public.review_employee_task(uuid,text,text) from public, anon;
grant execute on function public.review_employee_task(uuid,text,text) to authenticated, service_role;
