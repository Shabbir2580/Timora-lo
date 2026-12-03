-- Only the server-side service key may reconcile a Razorpay response.
-- Browser admins can begin a refund attempt but cannot claim a gateway refund
-- was processed without the server verifying Razorpay's response.
drop function if exists public.complete_razorpay_return_refund(uuid,text,bigint,text);

create or replace function public.complete_razorpay_return_refund(
  p_return_request_id uuid,
  p_refund_id text,
  p_amount_paise bigint,
  p_gateway_status text,
  p_actor_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_return public.return_requests%rowtype;
  v_new_status text;
begin
  if coalesce(auth.jwt()->>'role','') <> 'service_role' then
    raise exception 'server-side refund reconciliation required';
  end if;
  if p_actor_id is null or not exists (
    select 1 from public.staff_roles sr
    where sr.user_id = p_actor_id and sr.role = 'admin'
  ) then raise exception 'administrator identity is invalid'; end if;
  if p_refund_id is null or p_refund_id !~ '^rfnd_[A-Za-z0-9]+$'
     or p_amount_paise is null or p_gateway_status not in ('pending','processed') then
    raise exception 'invalid Razorpay refund response';
  end if;

  select * into v_return from public.return_requests
   where id = p_return_request_id for update;
  if not found then raise exception 'return request not found'; end if;
  if v_return.status <> 'refund_pending'
     or v_return.refund_idempotency_key is null
     or v_return.refund_requested_amount_paise <> p_amount_paise then
    raise exception 'refund response does not match the active refund attempt';
  end if;
  if v_return.refund_gateway_refund_id is not null
     and v_return.refund_gateway_refund_id <> p_refund_id then
    raise exception 'Razorpay returned a different refund ID for the existing attempt';
  end if;

  v_new_status := case when p_gateway_status = 'processed' then 'refunded' else 'refund_pending' end;
  update public.return_requests
     set refund_gateway_refund_id = p_refund_id,
         refund_gateway_status = p_gateway_status,
         refund_gateway_updated_at = now(),
         status = v_new_status,
         refund_amount_paise = case when p_gateway_status = 'processed' then p_amount_paise else refund_amount_paise end,
         refund_reference = case when p_gateway_status = 'processed' then p_refund_id else refund_reference end
   where id = p_return_request_id;

  insert into public.staff_audit_log(actor_id, action, entity_type, entity_id, details)
  values (p_actor_id, 'razorpay_return_refund_reconciled', 'return_requests', p_return_request_id::text,
    jsonb_build_object('refund_id', p_refund_id, 'amount_paise', p_amount_paise, 'gateway_status', p_gateway_status));

  return jsonb_build_object('success', true, 'status', v_new_status, 'refund_id', p_refund_id);
end;
$$;

revoke all on function public.complete_razorpay_return_refund(uuid,text,bigint,text,uuid) from public, anon, authenticated;
grant execute on function public.complete_razorpay_return_refund(uuid,text,bigint,text,uuid) to service_role;
