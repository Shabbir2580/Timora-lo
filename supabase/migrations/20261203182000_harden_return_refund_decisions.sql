-- Harden return/refund decisions: database-only admin RPC, ordered transitions,
-- refund evidence, and immutable audit history.
begin;

alter table public.return_requests
  add column if not exists refund_reference text,
  add column if not exists refunded_at timestamptz,
  add column if not exists refunded_by uuid references auth.users(id) on delete set null;

alter table public.return_requests
  add constraint return_requests_refund_reference_length_check
  check (refund_reference is null or char_length(btrim(refund_reference)) between 1 and 160);

create or replace function public.timora_guard_return_request_lifecycle()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_order_total bigint;
  v_payment_status text;
  v_allowed boolean := false;
begin
  if tg_op = 'INSERT' then
    if new.status is distinct from 'requested' then
      raise exception 'new return requests must start as requested';
    end if;
    if new.refund_amount_paise is not null or new.refund_reference is not null
       or new.refunded_at is not null or new.refunded_by is not null then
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
    select o.total_paise, o.payment_status
      into v_order_total, v_payment_status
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

drop trigger if exists timora_guard_return_request_lifecycle on public.return_requests;
create trigger timora_guard_return_request_lifecycle
before insert or update on public.return_requests
for each row execute function public.timora_guard_return_request_lifecycle();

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
as $$
declare
  v_actor uuid := auth.uid();
  v_return public.return_requests%rowtype;
  v_note text := left(btrim(coalesce(p_staff_note, '')), 1500);
  v_refund_reference text := case when p_status = 'refunded' then nullif(left(btrim(coalesce(p_refund_reference, '')), 160), '') else null end;
  v_new_amount bigint;
  v_old_note text := '';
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

  select * into v_return
    from public.return_requests
   where id = p_return_request_id
   for update;
  if not found then
    raise exception 'return request not found';
  end if;

  v_new_amount := case when p_status = 'refunded' then coalesce(p_refund_amount_paise, v_return.refund_amount_paise) else v_return.refund_amount_paise end;
  select coalesce(staff_note, '') into v_old_note
    from public.return_request_staff_notes
   where return_request_id = p_return_request_id;

  update public.return_requests
     set status = p_status,
         refund_amount_paise = v_new_amount,
         refund_reference = coalesce(v_refund_reference, refund_reference)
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
    values (
      v_actor,
      'return_request_updated',
      'return_requests',
      p_return_request_id::text,
      jsonb_build_object(
        'order_id', v_return.order_id,
        'customer_id', v_return.customer_id,
        'previous_status', v_return.status,
        'new_status', p_status,
        'refund_amount_paise', v_new_amount,
        'refund_reference_supplied', v_refund_reference is not null
      )
    );
  end if;

  return jsonb_build_object(
    'success', true,
    'return_request_id', p_return_request_id,
    'status', p_status,
    'refund_amount_paise', v_new_amount
  );
end;
$$;

revoke all on function public.timora_guard_return_request_lifecycle() from public, anon, authenticated;
revoke all on function public.admin_update_return_request(uuid,text,bigint,text,text) from public, anon;
grant execute on function public.admin_update_return_request(uuid,text,bigint,text,text) to authenticated;

revoke update, delete on public.return_requests from authenticated;

commit;
