-- Record the staff actor for COD collection and product-review moderation.
create or replace function public.mark_cod_collected(p_order_id uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_order public.orders%rowtype;
begin
  if auth.uid() is null or not exists (
    select 1 from public.staff_roles
    where user_id = auth.uid() and role in ('admin','employee')
  ) then
    raise exception 'permission denied';
  end if;

  select * into v_order
  from public.orders where id = p_order_id for update;

  if not found
     or v_order.payment_provider <> 'cod'
     or v_order.order_status <> 'delivered'
     or v_order.payment_status = 'paid'
     or v_order.cod_approved_at is null then
    raise exception 'COD can only be collected for an approved delivered order';
  end if;

  update public.orders
  set payment_status = 'paid',
      cod_collected_at = now(),
      payment_verified_at = now(),
      updated_at = now()
  where id = p_order_id;

  insert into public.staff_audit_log(actor_id, action, entity_type, entity_id, details)
  values (
    auth.uid(),
    'cod_payment_collected',
    'orders',
    p_order_id::text,
    jsonb_build_object(
      'payment_provider', 'cod',
      'payment_status_before', v_order.payment_status,
      'payment_status_after', 'paid',
      'order_status', v_order.order_status,
      'total_paise', v_order.total_paise
    )
  );

  return jsonb_build_object('success', true, 'order_id', p_order_id, 'payment_status', 'paid');
end;
$function$;

create or replace function public.moderate_product_review(p_review_id uuid, p_decision text)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_review public.product_reviews%rowtype;
begin
  if auth.uid() is null or not exists (
    select 1 from public.staff_roles
    where user_id = auth.uid() and role in ('admin','employee')
  ) then
    raise exception 'permission denied';
  end if;

  if p_decision is null or p_decision not in ('approved','rejected') then
    raise exception 'invalid moderation decision';
  end if;

  select * into v_review
  from public.product_reviews
  where id = p_review_id
  for update;

  if not found then
    raise exception 'review not found';
  end if;

  if v_review.status = p_decision then
    return jsonb_build_object(
      'success', true,
      'review_id', p_review_id,
      'status', p_decision,
      'unchanged', true
    );
  end if;

  update public.product_reviews
  set status = p_decision, updated_at = now()
  where id = p_review_id;

  insert into public.staff_audit_log(actor_id, action, entity_type, entity_id, details)
  values (
    auth.uid(),
    'product_review_moderated',
    'product_reviews',
    p_review_id::text,
    jsonb_build_object(
      'product_id', v_review.product_id,
      'customer_id', v_review.customer_id,
      'previous_status', v_review.status,
      'new_status', p_decision,
      'rating', v_review.rating
    )
  );

  return jsonb_build_object('success', true, 'review_id', p_review_id, 'status', p_decision);
end;
$function$;

revoke all on function public.mark_cod_collected(uuid) from public, anon;
grant execute on function public.mark_cod_collected(uuid) to authenticated, service_role;
revoke all on function public.moderate_product_review(uuid,text) from public, anon;
grant execute on function public.moderate_product_review(uuid,text) to authenticated, service_role;
