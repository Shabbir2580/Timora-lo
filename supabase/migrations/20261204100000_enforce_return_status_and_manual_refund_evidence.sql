create or replace function public.admin_update_return_request(
  p_return_request_id uuid,
  p_status text,
  p_refund_amount_paise bigint default null,
  p_refund_reference text default null,
  p_staff_note text default ''
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_actor uuid := auth.uid();
  v_return public.return_requests%rowtype;
  v_order public.orders%rowtype;
  v_note text := left(btrim(coalesce(p_staff_note, '')), 1500);
  v_refund_reference text := case when p_status = 'refunded' then nullif(left(btrim(coalesce(p_refund_reference, '')), 160), '') else null end;
  v_new_amount bigint;
  v_old_note text := '';
  v_transition_allowed boolean := false;
begin
  if v_actor is null or not exists (
    select 1 from public.staff_roles sr
    where sr.user_id = v_actor and sr.role = 'admin'
  ) then
    raise exception 'permission denied';
  end if;
  if p_return_request_id is null or p_status is null
     or p_status not in ('requested','under_review','approved','rejected','pickup_scheduled','received','refund_pending','refunded','closed') then
    raise exception 'invalid return request or status';
  end if;
  if p_refund_amount_paise is not null and p_refund_amount_paise <= 0 then
    raise exception 'refund amount must be greater than zero';
  end if;
  if char_length(coalesce(p_staff_note,'')) > 1500
     or char_length(coalesce(p_refund_reference,'')) > 160 then
    raise exception 'note or refund reference is too long';
  end if;
  select * into v_return from public.return_requests where id = p_return_request_id for update;
  if not found then raise exception 'return request not found'; end if;

  v_transition_allowed := p_status = v_return.status
    or case v_return.status
      when 'requested' then p_status in ('under_review','rejected')
      when 'under_review' then p_status in ('approved','rejected')
      when 'approved' then p_status in ('pickup_scheduled','received','refund_pending','closed')
      when 'pickup_scheduled' then p_status in ('received','closed')
      when 'received' then p_status in ('refund_pending','closed')
      when 'refund_pending' then p_status in ('refunded','closed')
      when 'refunded' then p_status = 'closed'
      when 'rejected' then p_status = 'closed'
      when 'closed' then false
      else false
    end;
  if not v_transition_allowed then
    raise exception 'invalid return status transition: % to %', v_return.status, p_status;
  end if;

  select * into v_order from public.orders
   where id = v_return.order_id and customer_id = v_return.customer_id for update;
  if not found then raise exception 'associated order not found'; end if;

  v_new_amount := case when p_status = 'refunded'
    then coalesce(p_refund_amount_paise, v_return.refund_amount_paise)
    else v_return.refund_amount_paise end;

  if p_status = 'refunded' then
    if v_order.payment_status <> 'paid' then raise exception 'cannot record a refund for an order that is not paid'; end if;
    if v_order.payment_provider = 'razorpay' then raise exception 'Razorpay refunds must be reconciled through the verified gateway workflow'; end if;
    if v_new_amount is null or v_new_amount <= 0 or v_new_amount > v_order.total_paise then
      raise exception 'a valid refund amount not exceeding the order total is required';
    end if;
    if v_refund_reference is null then raise exception 'a verified bank or payment-provider reference is required'; end if;
  end if;

  select coalesce(staff_note, '') into v_old_note
    from public.return_request_staff_notes where return_request_id = p_return_request_id;

  update public.return_requests
     set status = p_status,
         refund_amount_paise = v_new_amount,
         refund_reference = coalesce(v_refund_reference, refund_reference),
         refunded_at = case when p_status = 'refunded' then coalesce(refunded_at, now()) else refunded_at end,
         refunded_by = case when p_status = 'refunded' then coalesce(refunded_by, v_actor) else refunded_by end
   where id = p_return_request_id;

  insert into public.return_request_staff_notes(return_request_id, staff_note)
  values (p_return_request_id, v_note)
  on conflict (return_request_id) do update
    set staff_note = excluded.staff_note, updated_at = now();

  if p_status is distinct from v_return.status
     or v_new_amount is distinct from v_return.refund_amount_paise
     or v_refund_reference is not null
     or v_note is distinct from v_old_note then
    insert into public.staff_audit_log(actor_id, action, entity_type, entity_id, details)
    values (v_actor,'return_request_updated','return_requests',p_return_request_id::text,
      jsonb_build_object('order_id',v_return.order_id,'customer_id',v_return.customer_id,
        'previous_status',v_return.status,'new_status',p_status,'refund_amount_paise',v_new_amount,
        'refund_reference_supplied',v_refund_reference is not null));
  end if;

  return jsonb_build_object('success',true,'return_request_id',p_return_request_id,'status',p_status,'refund_amount_paise',v_new_amount);
end;
$function$;

revoke all on function public.admin_update_return_request(uuid,text,bigint,text,text) from public, anon;
grant execute on function public.admin_update_return_request(uuid,text,bigint,text,text) to authenticated;
