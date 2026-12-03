-- Persist Razorpay refund attempts before calling the gateway, then reconcile
-- using Razorpay's idempotency key so retries cannot create duplicate refunds.
begin;

alter table public.return_requests
  add column if not exists refund_idempotency_key text,
  add column if not exists refund_requested_amount_paise bigint,
  add column if not exists refund_gateway_refund_id text,
  add column if not exists refund_gateway_status text,
  add column if not exists refund_gateway_updated_at timestamptz;

alter table public.return_requests
  add constraint return_requests_refund_attempt_amount_check
  check (refund_requested_amount_paise is null or refund_requested_amount_paise > 0),
  add constraint return_requests_refund_gateway_status_check
  check (refund_gateway_status is null or refund_gateway_status in ('pending','processed','failed')),
  add constraint return_requests_refund_gateway_id_check
  check (refund_gateway_refund_id is null or refund_gateway_refund_id ~ '^rfnd_[A-Za-z0-9]+$');

create unique index if not exists return_requests_refund_idempotency_uidx
  on public.return_requests(refund_idempotency_key)
  where refund_idempotency_key is not null;
create unique index if not exists return_requests_gateway_refund_uidx
  on public.return_requests(refund_gateway_refund_id)
  where refund_gateway_refund_id is not null;

create or replace function public.timora_guard_return_request_lifecycle()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_order_total bigint;
  v_payment_status text;
  v_payment_provider text;
  v_allowed boolean := false;
begin
  if tg_op = 'INSERT' then
    if new.status is distinct from 'requested' then
      raise exception 'new return requests must start as requested';
    end if;
    if new.refund_amount_paise is not null or new.refund_reference is not null
       or new.refunded_at is not null or new.refunded_by is not null
       or new.refund_idempotency_key is not null
       or new.refund_requested_amount_paise is not null
       or new.refund_gateway_refund_id is not null
       or new.refund_gateway_status is not null then
      raise exception 'refund details cannot be set when a request is created';
    end if;
    new.updated_at := now();
    return new;
  end if;

  if auth.uid() is null or not exists (
    select 1 from public.staff_roles sr
    where sr.user_id = auth.uid() and sr.role = 'admin'
  ) then
    raise exception 'only an administrator can change a return request';
  end if;

  if new.order_id is distinct from old.order_id
    or new.customer_id is distinct from old.customer_id
    or new.reason is distinct from old.reason
    or new.customer_note is distinct from old.customer_note
    or new.created_at is distinct from old.created_at
  then
    raise exception 'return request details and ownership cannot be changed';
  end if;

  if new.status is distinct from old.status then
    v_allowed := case old.status
      when 'requested' then new.status in ('under_review', 'rejected')
      when 'under_review' then new.status in ('approved', 'rejected')
      when 'approved' then new.status in ('pickup_scheduled', 'received', 'refund_pending', 'closed')
      when 'pickup_scheduled' then new.status in ('received', 'closed')
      when 'received' then new.status in ('refund_pending', 'closed')
      when 'refund_pending' then new.status in ('refunded', 'closed')
      when 'refunded' then new.status = 'closed'
      when 'rejected' then new.status = 'closed'
      when 'closed' then false
      else false
    end;
    if not v_allowed then
      raise exception 'invalid return status transition: % -> %', old.status, new.status;
    end if;
  end if;

  if old.status = 'refunded' and (
    new.refund_amount_paise is distinct from old.refund_amount_paise
    or new.refund_reference is distinct from old.refund_reference
    or new.refunded_at is distinct from old.refunded_at
    or new.refunded_by is distinct from old.refunded_by
    or new.refund_gateway_refund_id is distinct from old.refund_gateway_refund_id
    or new.refund_gateway_status is distinct from old.refund_gateway_status
  ) then
    raise exception 'confirmed refund details cannot be changed';
  end if;

  if new.status <> 'refunded' and new.refund_amount_paise is distinct from old.refund_amount_paise then
    raise exception 'refund amount can only be recorded when confirming a refund';
  end if;

  if new.refund_amount_paise is not null then
    if new.refund_amount_paise <= 0 then
      raise exception 'refund amount must be greater than zero';
    end if;
    select o.total_paise, o.payment_status, o.payment_provider
      into v_order_total, v_payment_status, v_payment_provider
      from public.orders o
     where o.id = new.order_id and o.customer_id = new.customer_id;
    if not found then
      raise exception 'return order not found';
    end if;
    if new.refund_amount_paise > v_order_total then
      raise exception 'refund amount cannot exceed the order total';
    end if;
  end if;

  if new.status = 'refunded' then
    if new.refund_amount_paise is null or new.refund_reference is null
       or btrim(new.refund_reference) = '' then
      raise exception 'confirmed refund amount and payment-provider or transfer reference are required';
    end if;
    if v_payment_status is distinct from 'paid' then
      raise exception 'an unpaid order cannot be marked refunded';
    end if;
    if v_payment_provider = 'razorpay' and (
      new.refund_gateway_status is distinct from 'processed'
      or new.refund_gateway_refund_id is null
      or new.refund_reference is distinct from new.refund_gateway_refund_id
      or new.refund_requested_amount_paise is distinct from new.refund_amount_paise
    ) then
      raise exception 'Razorpay refunds must be processed and confirmed by the gateway before marking refunded';
    end if;
    if old.status <> 'refunded' then
      new.refunded_at := now();
      new.refunded_by := auth.uid();
    end if;
  elsif new.refund_reference is distinct from old.refund_reference
     or new.refunded_at is distinct from old.refunded_at
     or new.refunded_by is distinct from old.refunded_by then
    raise exception 'refund confirmation fields may only be set when marking refunded';
  end if;

  new.updated_at := now();
  return new;
end;
$$;

create or replace function public.begin_razorpay_return_refund(
  p_return_request_id uuid,
  p_amount_paise bigint
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor uuid := auth.uid();
  v_return public.return_requests%rowtype;
  v_payment_id text;
  v_total bigint;
  v_provider text;
  v_payment_status text;
  v_key text;
begin
  if v_actor is null or not exists (
    select 1 from public.staff_roles sr
    where sr.user_id = v_actor and sr.role = 'admin'
  ) then raise exception 'permission denied'; end if;

  if p_return_request_id is null or p_amount_paise is null or p_amount_paise <= 0 then
    raise exception 'a valid return request and positive refund amount are required';
  end if;

  select * into v_return from public.return_requests
   where id = p_return_request_id for update;
  if not found then raise exception 'return request not found'; end if;
  if v_return.status <> 'refund_pending' then
    raise exception 'return request must be in refund_pending status';
  end if;

  select o.payment_reference, o.total_paise, o.payment_provider, o.payment_status
    into v_payment_id, v_total, v_provider, v_payment_status
    from public.orders o
   where o.id = v_return.order_id and o.customer_id = v_return.customer_id;
  if not found then raise exception 'associated order not found'; end if;
  if v_provider <> 'razorpay' or v_payment_status <> 'paid'
     or v_payment_id is null or v_payment_id !~ '^pay_[A-Za-z0-9]+$' then
    raise exception 'this order does not have a verified Razorpay payment';
  end if;
  if p_amount_paise > v_total then raise exception 'refund amount cannot exceed the order total'; end if;

  if v_return.refund_idempotency_key is not null then
    if v_return.refund_requested_amount_paise <> p_amount_paise then
      raise exception 'a refund attempt already exists for a different amount; reconcile it before changing the amount';
    end if;
    if v_return.refund_gateway_status = 'processed' then
      raise exception 'this refund has already been processed';
    end if;
    v_key := v_return.refund_idempotency_key;
  else
    v_key := gen_random_uuid()::text;
    update public.return_requests
       set refund_idempotency_key = v_key,
           refund_requested_amount_paise = p_amount_paise,
           refund_gateway_status = 'pending',
           refund_gateway_updated_at = now()
     where id = p_return_request_id;
    insert into public.staff_audit_log(actor_id, action, entity_type, entity_id, details)
    values (v_actor, 'razorpay_return_refund_started', 'return_requests', p_return_request_id::text,
      jsonb_build_object('order_id', v_return.order_id, 'amount_paise', p_amount_paise));
  end if;

  return jsonb_build_object(
    'success', true,
    'idempotency_key', v_key,
    'payment_id', v_payment_id,
    'amount_paise', p_amount_paise,
    'existing_refund_id', v_return.refund_gateway_refund_id
  );
end;
$$;

create or replace function public.complete_razorpay_return_refund(
  p_return_request_id uuid,
  p_refund_id text,
  p_amount_paise bigint,
  p_gateway_status text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor uuid := auth.uid();
  v_return public.return_requests%rowtype;
  v_new_status text;
begin
  if v_actor is null or not exists (
    select 1 from public.staff_roles sr
    where sr.user_id = v_actor and sr.role = 'admin'
  ) then raise exception 'permission denied'; end if;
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
  values (v_actor, 'razorpay_return_refund_reconciled', 'return_requests', p_return_request_id::text,
    jsonb_build_object('refund_id', p_refund_id, 'amount_paise', p_amount_paise, 'gateway_status', p_gateway_status));

  return jsonb_build_object('success', true, 'status', v_new_status, 'refund_id', p_refund_id);
end;
$$;

revoke all on function public.timora_guard_return_request_lifecycle() from public, anon, authenticated;
revoke all on function public.begin_razorpay_return_refund(uuid,bigint) from public, anon;
revoke all on function public.complete_razorpay_return_refund(uuid,text,bigint,text) from public, anon;
grant execute on function public.begin_razorpay_return_refund(uuid,bigint) to authenticated;
grant execute on function public.complete_razorpay_return_refund(uuid,text,bigint,text) to authenticated;

commit;
