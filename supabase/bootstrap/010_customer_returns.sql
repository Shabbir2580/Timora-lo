begin;
-- 20261015000000_customer_return_requests
-- Timora customer return requests
-- Apply this migration in the Supabase SQL editor before enabling the Returns page.
-- Requests are only allowed for delivered orders and within 30 days of delivery.
create table if not exists public.return_requests (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references public.orders(id) on delete restrict,
  customer_id uuid not null references auth.users(id) on delete restrict,
  reason text not null check (reason in ('damaged', 'wrong_item', 'missing_item', 'not_as_described', 'other')),
  customer_note text not null default '' check (char_length(customer_note) <= 1500),
  status text not null default 'requested' check (status in ('requested', 'under_review', 'approved', 'rejected', 'pickup_scheduled', 'received', 'refund_pending', 'refunded', 'closed')),
  staff_note text,
  refund_amount_paise bigint check (refund_amount_paise is null or refund_amount_paise >= 0),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint return_requests_one_active_per_order unique (order_id)
);

alter table public.return_requests enable row level security;

drop policy if exists "Customers can view own return requests" on public.return_requests;
create policy "Customers can view own return requests"
  on public.return_requests for select to authenticated
  using (customer_id = auth.uid());

drop policy if exists "Customers can request returns for eligible delivered orders" on public.return_requests;
create policy "Customers can request returns for eligible delivered orders"
  on public.return_requests for insert to authenticated
  with check (
    customer_id = auth.uid()
    and exists (
      select 1 from public.orders o
      where o.id = order_id
        and o.customer_id = auth.uid()
        and o.order_status = 'delivered'
        and o.delivered_at is not null
        and o.delivered_at >= now() - interval '30 days'
    )
  );

drop policy if exists "Staff can view return requests" on public.return_requests;
create policy "Staff can view return requests"
  on public.return_requests for select to authenticated
  using (
    exists (
      select 1 from public.staff_roles sr
      where sr.user_id = auth.uid() and sr.role in ('admin', 'employee')
    )
  );

drop policy if exists "Admins can update return requests" on public.return_requests;
create policy "Admins can update return requests"
  on public.return_requests for update to authenticated
  using (
    exists (
      select 1 from public.staff_roles sr
      where sr.user_id = auth.uid() and sr.role = 'admin'
    )
  )
  with check (
    exists (
      select 1 from public.staff_roles sr
      where sr.user_id = auth.uid() and sr.role = 'admin'
    )
  );

create index if not exists return_requests_customer_created_idx
  on public.return_requests (customer_id, created_at desc);
create index if not exists return_requests_status_created_idx
  on public.return_requests (status, created_at desc);

create or replace function public.set_return_request_updated_at()
returns trigger language plpgsql set search_path = public
as $$
begin
  new.updated_at = now();
  return new;
end;
$$;

drop trigger if exists return_requests_updated_at on public.return_requests;
create trigger return_requests_updated_at
before update on public.return_requests
for each row execute function public.set_return_request_updated_at();

-- 20261015000001_do_not_assume_return_window
-- Do not assume a return window until Timora publishes its actual customer policy.
-- Customers can submit a request for a delivered order; staff reviews eligibility.
drop policy if exists "Customers can request returns for eligible delivered orders" on public.return_requests;
create policy "Customers can request returns for eligible delivered orders"
  on public.return_requests for insert to authenticated
  with check (
    customer_id = auth.uid()
    and exists (
      select 1 from public.orders o
      where o.id = order_id
        and o.customer_id = auth.uid()
        and o.order_status = 'delivered'
        and o.delivered_at is not null
    )
  );

-- 20261015000002_allow_return_resubmission_after_closure
-- Permit a customer to submit a new return request if the previous request
-- was rejected or closed, while preventing multiple unresolved requests.
-- Existing requests are preserved.
alter table public.return_requests
  drop constraint if exists return_requests_one_active_per_order;

drop index if exists public.return_requests_one_active_per_order_idx;

create unique index if not exists return_requests_one_active_per_order_idx
  on public.return_requests (order_id)
  where status not in ('rejected', 'closed');

-- 20261015000003_private_return_staff_notes
-- Keep internal return-review notes out of customer-readable return_requests rows.
create table if not exists public.return_request_staff_notes (
  return_request_id uuid primary key
    references public.return_requests(id) on delete cascade,
  staff_note text not null default '' check (char_length(staff_note) <= 1500),
  updated_at timestamptz not null default now()
);

alter table public.return_request_staff_notes enable row level security;

drop policy if exists "Staff can view private return notes" on public.return_request_staff_notes;
create policy "Staff can view private return notes"
  on public.return_request_staff_notes for select to authenticated
  using (
    exists (
      select 1 from public.staff_roles sr
      where sr.user_id = auth.uid() and sr.role in ('admin', 'employee')
    )
  );

drop policy if exists "Admins can insert private return notes" on public.return_request_staff_notes;
create policy "Admins can insert private return notes"
  on public.return_request_staff_notes for insert to authenticated
  with check (
    exists (
      select 1 from public.staff_roles sr
      where sr.user_id = auth.uid() and sr.role = 'admin'
    )
  );

drop policy if exists "Admins can update private return notes" on public.return_request_staff_notes;
create policy "Admins can update private return notes"
  on public.return_request_staff_notes for update to authenticated
  using (
    exists (
      select 1 from public.staff_roles sr
      where sr.user_id = auth.uid() and sr.role = 'admin'
    )
  )
  with check (
    exists (
      select 1 from public.staff_roles sr
      where sr.user_id = auth.uid() and sr.role = 'admin'
    )
  );

insert into public.return_request_staff_notes (return_request_id, staff_note)
select id, staff_note
from public.return_requests
where staff_note is not null and btrim(staff_note) <> ''
on conflict (return_request_id) do update
set staff_note = excluded.staff_note, updated_at = now();

alter table public.return_requests drop column if exists staff_note;

create or replace function public.set_return_staff_note_updated_at()
returns trigger language plpgsql set search_path = public
as $$
begin
  new.updated_at = now();
  return new;
end;
$$;

drop trigger if exists return_request_staff_notes_updated_at on public.return_request_staff_notes;
create trigger return_request_staff_notes_updated_at
before update on public.return_request_staff_notes
for each row execute function public.set_return_staff_note_updated_at();

-- 20261203182000_harden_return_refund_decisions
-- Harden return/refund decisions: database-only admin RPC, ordered transitions,
-- refund evidence, and immutable audit history.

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
  v_prior_refunds bigint;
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

  if old.refunded_at is not null and (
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
     where o.id = new.order_id and o.customer_id = new.customer_id for update;
    if not found then
      raise exception 'return order not found';
    end if;
    select coalesce(sum(rr.refund_amount_paise),0) into v_prior_refunds from public.return_requests rr where rr.order_id=new.order_id and rr.id<>new.id and rr.refunded_at is not null;
    if new.refund_amount_paise + v_prior_refunds > v_order_total then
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

-- 20261204100000_enforce_return_status_and_manual_refund_evidence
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

-- 20261204200000_add_item_level_return_inspection
alter table public.purchase_receipt_items
  drop constraint if exists purchase_receipt_items_batch_source_check;
alter table public.purchase_receipt_items
  add constraint purchase_receipt_items_batch_source_check
  check (batch_source in ('supplier_receipt','stock_adjustment','order_release','customer_return'));

create table if not exists public.return_request_items (
  id uuid primary key default gen_random_uuid(),
  return_request_id uuid not null references public.return_requests(id) on delete restrict,
  order_item_id uuid not null references public.order_items(id) on delete restrict,
  product_id uuid not null references public.products(id) on delete restrict,
  product_name text not null,
  claimed_quantity integer not null check (claimed_quantity between 1 and 100000),
  inspected_quantity integer check (inspected_quantity between 0 and 100000),
  disposition text check (disposition in ('restock','damaged','quarantine','not_received')),
  inspection_note text not null default '',
  unit_cost_paise bigint,
  inspected_by uuid references auth.users(id) on delete set null,
  inspected_at timestamptz,
  restocked_at timestamptz,
  created_at timestamptz not null default now(),
  unique(return_request_id, order_item_id),
  check (char_length(inspection_note) <= 1000),
  check (
    (disposition is null and inspected_quantity is null and inspected_at is null and inspected_by is null and restocked_at is null)
    or (disposition is not null and inspected_quantity is not null and inspected_at is not null and inspected_by is not null)
  ),
  check ((disposition <> 'not_received') or inspected_quantity = 0),
  check ((disposition <> 'restock') or inspected_quantity > 0)
);

create index if not exists return_request_items_request_idx
  on public.return_request_items(return_request_id);
create index if not exists return_request_items_order_item_idx
  on public.return_request_items(order_item_id);

alter table public.return_request_items enable row level security;
revoke all on public.return_request_items from anon, authenticated;
grant select on public.return_request_items to authenticated;

create policy "Customers and staff can read return request items"
on public.return_request_items for select to authenticated
using (
  exists (
    select 1 from public.return_requests rr
    where rr.id = return_request_items.return_request_id
      and (rr.customer_id = (select auth.uid())
        or exists (select 1 from public.staff_roles sr where sr.user_id = (select auth.uid()) and sr.role in ('admin','employee')))
  )
);

create or replace function public.create_customer_return_request(
  p_order_id uuid,
  p_reason text,
  p_customer_note text,
  p_items jsonb
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor uuid := auth.uid();
  v_order public.orders%rowtype;
  v_item jsonb;
  v_order_item public.order_items%rowtype;
  v_request_id uuid;
  v_qty integer;
  v_cost bigint;
begin
  if v_actor is null then raise exception 'Authentication required'; end if;
  if p_order_id is null or p_reason is null or p_reason not in ('damaged','wrong_item','missing_item','not_as_described','other') then
    raise exception 'Invalid order or return reason';
  end if;
  if char_length(coalesce(p_customer_note,'')) > 1500 then raise exception 'Return note is too long'; end if;
  if p_items is null or jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) < 1 or jsonb_array_length(p_items) > 50 then
    raise exception 'Select at least one product to return';
  end if;

  select * into v_order from public.orders
   where id = p_order_id and customer_id = v_actor
   for update;
  if not found or v_order.order_status <> 'delivered' or v_order.delivered_at is null then
    raise exception 'Only your delivered orders can be returned';
  end if;
  if exists(select 1 from public.return_requests rr where rr.order_id=p_order_id and rr.status not in ('rejected','closed')) then
    raise exception 'An active return request already exists for this order';
  end if;
  if (select count(*) from jsonb_array_elements(p_items))
     <> (select count(distinct (value->>'orderItemId')::uuid) from jsonb_array_elements(p_items)) then
    raise exception 'Each order item can be selected only once';
  end if;

  insert into public.return_requests(order_id,customer_id,reason,customer_note)
  values(p_order_id,v_actor,p_reason,btrim(coalesce(p_customer_note,'')))
  returning id into v_request_id;

  for v_item in select value from jsonb_array_elements(p_items) loop
    if coalesce(v_item->>'quantity','') !~ '^[0-9]+$' then raise exception 'Return quantities must be whole numbers'; end if;
    v_qty := (v_item->>'quantity')::integer;
    if v_qty < 1 then raise exception 'Return quantity must be at least one'; end if;
    select * into v_order_item from public.order_items
     where id=(v_item->>'orderItemId')::uuid and order_id=p_order_id
     for update;
    if not found or v_qty > v_order_item.quantity then raise exception 'Return quantity exceeds the purchased quantity'; end if;

    if exists (
      select 1 from public.return_request_items ri
      join public.return_requests rr on rr.id=ri.return_request_id
      where ri.order_item_id=v_order_item.id and rr.status not in ('rejected','closed')
    ) then raise exception 'An active return already exists for one of the selected products'; end if;

    select case when sum(a.quantity)>0
      then round(sum(a.quantity::numeric*a.unit_cost_paise)/sum(a.quantity))::bigint end
      into v_cost
      from public.inventory_batch_allocations a
     where a.order_item_id=v_order_item.id;

    if v_cost is null then
      select s.unit_cost_paise into v_cost
        from public.order_item_cost_snapshots s
       where s.order_item_id=v_order_item.id;
    end if;
    if v_cost is null then
      select pc.unit_cost_paise into v_cost
        from public.product_costs pc
       where pc.product_id=v_order_item.product_id;
    end if;

    insert into public.return_request_items(
      return_request_id,order_item_id,product_id,product_name,claimed_quantity,unit_cost_paise
    ) values (
      v_request_id,v_order_item.id,v_order_item.product_id::uuid,v_order_item.product_name,v_qty,v_cost
    );
  end loop;

  return v_request_id;
end;
$$;

revoke all on function public.create_customer_return_request(uuid,text,text,jsonb) from public,anon;
grant execute on function public.create_customer_return_request(uuid,text,text,jsonb) to authenticated;

create or replace function public.admin_inspect_return_item(
  p_return_item_id uuid,
  p_disposition text,
  p_inspected_quantity integer,
  p_note text default ''
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor uuid := auth.uid();
  v_item public.return_request_items%rowtype;
  v_request public.return_requests%rowtype;
  v_product public.products%rowtype;
  v_previous integer;
  v_cost bigint;
  v_email text := auth.jwt()->>'email';
begin
  if v_actor is null or not exists(select 1 from public.staff_roles sr where sr.user_id=v_actor and sr.role='admin') then
    raise exception 'Only an administrator can inspect returned items';
  end if;
  if p_disposition is null or p_disposition not in ('restock','damaged','quarantine','not_received')
     or p_inspected_quantity is null or p_inspected_quantity < 0
     or char_length(coalesce(p_note,'')) > 1000 then
    raise exception 'Invalid inspection details';
  end if;

  select * into v_item from public.return_request_items where id=p_return_item_id for update;
  if not found then raise exception 'Return item not found'; end if;
  select * into v_request from public.return_requests where id=v_item.return_request_id for update;
  if v_request.status not in ('approved','pickup_scheduled','received') then
    raise exception 'Approve the return before recording inspection';
  end if;
  if v_item.disposition is not null then raise exception 'This item has already been inspected'; end if;
  if p_inspected_quantity > v_item.claimed_quantity then raise exception 'Received quantity cannot exceed the claimed quantity'; end if;
  if p_disposition='not_received' and p_inspected_quantity<>0 then raise exception 'Not received must have a quantity of zero'; end if;
  if p_disposition='restock' and p_inspected_quantity=0 then raise exception 'Restock requires at least one received unit'; end if;

  select * into v_product from public.products where id=v_item.product_id for update;
  if not found then raise exception 'Product no longer exists'; end if;
  v_cost := v_item.unit_cost_paise;
  if p_disposition='restock' then
    if v_cost is null or v_cost <= 0 then
      select pc.unit_cost_paise into v_cost from public.product_costs pc where pc.product_id=v_item.product_id;
    end if;
    if v_cost is null or v_cost <= 0 then raise exception 'Cannot restock until a valid product cost is recorded'; end if;
  end if;

  update public.return_request_items
     set disposition=p_disposition,
         inspected_quantity=p_inspected_quantity,
         inspection_note=btrim(coalesce(p_note,'')),
         inspected_by=v_actor,
         inspected_at=now(),
         unit_cost_paise=coalesce(unit_cost_paise,v_cost),
         restocked_at=case when p_disposition='restock' then now() else null end
   where id=p_return_item_id;

  if p_disposition='restock' then
    v_previous := v_product.stock;
    insert into public.purchase_receipt_items(
      receipt_id,product_id,product_name,quantity_received,quantity_remaining,
      unit_cost_paise,line_subtotal_paise,allocated_extra_cost_paise,
      landed_unit_cost_paise,line_landed_cost_paise,batch_source,source_reference
    ) values (
      null,v_product.id,v_product.name,p_inspected_quantity,p_inspected_quantity,
      v_cost,p_inspected_quantity::bigint*v_cost,0,v_cost,
      p_inspected_quantity::bigint*v_cost,'customer_return',
      'Restocked from return request '||v_request.id::text
    );
    perform set_config('timora.stock_movement_handled','true',true);
    update public.products set stock=stock+p_inspected_quantity,updated_at=now() where id=v_product.id;
    insert into public.stock_movements(
      product_id,product_name,actor_id,actor_email,previous_stock,new_stock,change_quantity,reason
    ) values (
      v_product.id,v_product.name,v_actor,v_email,v_previous,v_previous+p_inspected_quantity,
      p_inspected_quantity,'Inspected customer return: '||v_request.id::text
    );
    perform set_config('timora.stock_movement_handled','false',true);
  end if;

  insert into public.staff_audit_log(actor_id,action,entity_type,entity_id,details)
  values(v_actor,'return_item_inspected','return_request_items',p_return_item_id::text,
    jsonb_build_object('return_request_id',v_request.id,'order_item_id',v_item.order_item_id,
      'disposition',p_disposition,'inspected_quantity',p_inspected_quantity,
      'restocked_quantity',case when p_disposition='restock' then p_inspected_quantity else 0 end));

  if not exists(select 1 from public.return_request_items where return_request_id=v_request.id and disposition is null) then
    update public.return_requests set status='received',updated_at=now()
     where id=v_request.id and status in ('approved','pickup_scheduled');
  end if;

  return jsonb_build_object('success',true,'return_item_id',p_return_item_id,
    'disposition',p_disposition,'inspected_quantity',p_inspected_quantity);
end;
$$;

revoke all on function public.admin_inspect_return_item(uuid,text,integer,text) from public,anon;
grant execute on function public.admin_inspect_return_item(uuid,text,integer,text) to authenticated;

-- 20261204201000_guard_cumulative_return_quantities
create or replace function private.guard_return_item_quantity()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_order_id uuid;
  v_order_item public.order_items%rowtype;
  v_prior_quantity integer;
begin
  select rr.order_id into v_order_id
    from public.return_requests rr
   where rr.id = new.return_request_id;
  if not found then raise exception 'Return request not found'; end if;

  select * into v_order_item
    from public.order_items oi
   where oi.id = new.order_item_id
   for update;
  if not found or v_order_item.order_id <> v_order_id
     or v_order_item.product_id::uuid <> new.product_id then
    raise exception 'Return item must belong to the request order and product';
  end if;

  select coalesce(sum(ri.claimed_quantity),0)::integer
    into v_prior_quantity
    from public.return_request_items ri
    join public.return_requests rr on rr.id = ri.return_request_id
   where ri.order_item_id = new.order_item_id
     and rr.status <> 'rejected';

  if v_prior_quantity + new.claimed_quantity > v_order_item.quantity then
    raise exception 'Cumulative return quantity cannot exceed the quantity purchased';
  end if;
  return new;
end;
$$;

revoke all on function private.guard_return_item_quantity() from public,anon,authenticated;
drop trigger if exists guard_return_item_quantity on public.return_request_items;
create trigger guard_return_item_quantity
before insert on public.return_request_items
for each row execute function private.guard_return_item_quantity();
-- 20261204203000_add_audited_quarantine_release
alter table public.purchase_receipt_items
  drop constraint if exists purchase_receipt_items_batch_source_receipt_check;
alter table public.purchase_receipt_items
  add constraint purchase_receipt_items_batch_source_receipt_check
  check (
    (batch_source = 'supplier_receipt' and receipt_id is not null)
    or (batch_source in ('stock_adjustment','order_release','customer_return') and receipt_id is null)
  );

alter table public.return_request_items
  add column if not exists quarantine_released_quantity integer not null default 0,
  add column if not exists quarantine_released_at timestamptz,
  add column if not exists quarantine_released_by uuid references auth.users(id) on delete set null;

alter table public.return_request_items
  drop constraint if exists return_request_items_quarantine_release_check;
alter table public.return_request_items
  add constraint return_request_items_quarantine_release_check
  check (
    quarantine_released_quantity >= 0
    and quarantine_released_quantity <= coalesce(inspected_quantity,0)
    and (
      (quarantine_released_quantity = 0 and quarantine_released_at is null and quarantine_released_by is null)
      or (quarantine_released_quantity > 0 and quarantine_released_at is not null and quarantine_released_by is not null)
    )
    and (disposition = 'quarantine' or quarantine_released_quantity = 0)
  );

create or replace function public.admin_release_quarantined_return_item(
  p_return_item_id uuid,
  p_release_quantity integer,
  p_note text default ''
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor uuid := auth.uid();
  v_item public.return_request_items%rowtype;
  v_request public.return_requests%rowtype;
  v_product public.products%rowtype;
  v_previous integer;
  v_cost bigint;
  v_email text := auth.jwt()->>'email';
  v_remaining integer;
begin
  if v_actor is null or not exists(
    select 1 from public.staff_roles sr where sr.user_id=v_actor and sr.role='admin'
  ) then raise exception 'Only an administrator can release quarantined stock'; end if;
  if p_release_quantity is null or p_release_quantity < 1 or char_length(coalesce(p_note,'')) > 1000 then
    raise exception 'Enter a valid release quantity and note';
  end if;

  select * into v_item from public.return_request_items where id=p_return_item_id for update;
  if not found then raise exception 'Return item not found'; end if;
  if v_item.disposition <> 'quarantine' or v_item.inspected_quantity is null then
    raise exception 'Only inspected quarantined items can be released';
  end if;
  v_remaining := v_item.inspected_quantity - v_item.quarantine_released_quantity;
  if p_release_quantity > v_remaining then
    raise exception 'Release quantity exceeds the quarantined quantity remaining';
  end if;

  select * into v_request from public.return_requests where id=v_item.return_request_id;
  select * into v_product from public.products where id=v_item.product_id for update;
  if not found then raise exception 'Product no longer exists'; end if;

  v_cost := v_item.unit_cost_paise;
  if v_cost is null or v_cost <= 0 then
    select pc.unit_cost_paise into v_cost from public.product_costs pc where pc.product_id=v_item.product_id;
  end if;
  if v_cost is null or v_cost <= 0 then
    raise exception 'Cannot release stock until a valid product cost is recorded';
  end if;

  v_previous := v_product.stock;
  insert into public.purchase_receipt_items(
    receipt_id,product_id,product_name,quantity_received,quantity_remaining,
    unit_cost_paise,line_subtotal_paise,allocated_extra_cost_paise,
    landed_unit_cost_paise,line_landed_cost_paise,batch_source,source_reference
  ) values (
    null,v_product.id,v_product.name,p_release_quantity,p_release_quantity,
    v_cost,p_release_quantity::bigint*v_cost,0,v_cost,
    p_release_quantity::bigint*v_cost,'customer_return',
    'Quarantine release from return request '||v_request.id::text
  );

  perform set_config('timora.stock_movement_handled','true',true);
  update public.products set stock=stock+p_release_quantity,updated_at=now() where id=v_product.id;
  insert into public.stock_movements(
    product_id,product_name,actor_id,actor_email,previous_stock,new_stock,change_quantity,reason
  ) values (
    v_product.id,v_product.name,v_actor,v_email,v_previous,v_previous+p_release_quantity,
    p_release_quantity,'Quarantine release from customer return: '||v_request.id::text
  );
  perform set_config('timora.stock_movement_handled','false',true);

  update public.return_request_items
     set quarantine_released_quantity=quarantine_released_quantity+p_release_quantity,
         quarantine_released_at=now(),
         quarantine_released_by=v_actor,
         unit_cost_paise=coalesce(unit_cost_paise,v_cost)
   where id=p_return_item_id;

  insert into public.staff_audit_log(actor_id,action,entity_type,entity_id,details)
  values(v_actor,'return_quarantine_released','return_request_items',p_return_item_id::text,
    jsonb_build_object('return_request_id',v_request.id,'released_quantity',p_release_quantity,
      'total_released_quantity',v_item.quarantine_released_quantity+p_release_quantity,
      'remaining_quarantined_quantity',v_remaining-p_release_quantity,'note',btrim(coalesce(p_note,''))));

  return jsonb_build_object('success',true,'return_item_id',p_return_item_id,
    'released_quantity',p_release_quantity,'remaining_quarantined_quantity',v_remaining-p_release_quantity);
end;
$$;

revoke all on function public.admin_release_quarantined_return_item(uuid,integer,text) from public,anon;
grant execute on function public.admin_release_quarantined_return_item(uuid,integer,text) to authenticated;
-- 20261204210000_add_quarantine_release_ledger
create table if not exists public.return_quarantine_releases (
  id uuid primary key default gen_random_uuid(),
  return_request_item_id uuid not null references public.return_request_items(id) on delete restrict,
  quantity integer not null check (quantity > 0),
  unit_cost_paise bigint not null check (unit_cost_paise > 0),
  note text not null default '',
  released_by uuid not null references auth.users(id) on delete restrict,
  released_at timestamptz not null default now(),
  check (char_length(note) <= 1000)
);
create index if not exists return_quarantine_releases_date_idx
  on public.return_quarantine_releases(released_at desc);
create index if not exists return_quarantine_releases_item_idx
  on public.return_quarantine_releases(return_request_item_id);

alter table public.return_quarantine_releases enable row level security;
revoke all on public.return_quarantine_releases from anon,authenticated;
grant select on public.return_quarantine_releases to authenticated;
create policy "Authorized finance staff can read quarantine releases"
on public.return_quarantine_releases for select to authenticated
using (
  exists(select 1 from public.staff_roles sr where sr.user_id=(select auth.uid()) and sr.role='admin')
  or public.timora_has_staff_permission('view_profit_analytics')
);

create or replace function public.admin_release_quarantined_return_item(
  p_return_item_id uuid,
  p_release_quantity integer,
  p_note text default ''
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor uuid := auth.uid();
  v_item public.return_request_items%rowtype;
  v_request public.return_requests%rowtype;
  v_product public.products%rowtype;
  v_previous integer;
  v_cost bigint;
  v_email text := auth.jwt()->>'email';
  v_remaining integer;
  v_release_id uuid;
begin
  if v_actor is null or not exists(select 1 from public.staff_roles sr where sr.user_id=v_actor and sr.role='admin') then
    raise exception 'Only an administrator can release quarantined stock';
  end if;
  if p_release_quantity is null or p_release_quantity < 1 or char_length(coalesce(p_note,'')) > 1000 then
    raise exception 'Enter a valid release quantity and note';
  end if;
  select * into v_item from public.return_request_items where id=p_return_item_id for update;
  if not found then raise exception 'Return item not found'; end if;
  if v_item.disposition <> 'quarantine' or v_item.inspected_quantity is null then
    raise exception 'Only inspected quarantined items can be released';
  end if;
  v_remaining := v_item.inspected_quantity - v_item.quarantine_released_quantity;
  if p_release_quantity > v_remaining then raise exception 'Release quantity exceeds the quarantined quantity remaining'; end if;
  select * into v_request from public.return_requests where id=v_item.return_request_id;
  select * into v_product from public.products where id=v_item.product_id for update;
  if not found then raise exception 'Product no longer exists'; end if;
  v_cost := v_item.unit_cost_paise;
  if v_cost is null or v_cost <= 0 then
    select pc.unit_cost_paise into v_cost from public.product_costs pc where pc.product_id=v_item.product_id;
  end if;
  if v_cost is null or v_cost <= 0 then raise exception 'Cannot release stock until a valid product cost is recorded'; end if;

  v_previous := v_product.stock;
  insert into public.purchase_receipt_items(
    receipt_id,product_id,product_name,quantity_received,quantity_remaining,
    unit_cost_paise,line_subtotal_paise,allocated_extra_cost_paise,
    landed_unit_cost_paise,line_landed_cost_paise,batch_source,source_reference
  ) values (
    null,v_product.id,v_product.name,p_release_quantity,p_release_quantity,
    v_cost,p_release_quantity::bigint*v_cost,0,v_cost,
    p_release_quantity::bigint*v_cost,'customer_return',
    'Quarantine release from return request '||v_request.id::text
  );

  perform set_config('timora.stock_movement_handled','true',true);
  update public.products set stock=stock+p_release_quantity,updated_at=now() where id=v_product.id;
  insert into public.stock_movements(
    product_id,product_name,actor_id,actor_email,previous_stock,new_stock,change_quantity,reason
  ) values (
    v_product.id,v_product.name,v_actor,v_email,v_previous,v_previous+p_release_quantity,
    p_release_quantity,'Quarantine release from customer return: '||v_request.id::text
  );
  perform set_config('timora.stock_movement_handled','false',true);

  update public.return_request_items
     set quarantine_released_quantity=quarantine_released_quantity+p_release_quantity,
         quarantine_released_at=now(),
         quarantine_released_by=v_actor,
         unit_cost_paise=coalesce(unit_cost_paise,v_cost)
   where id=p_return_item_id;

  insert into public.return_quarantine_releases(return_request_item_id,quantity,unit_cost_paise,note,released_by)
  values(p_return_item_id,p_release_quantity,v_cost,btrim(coalesce(p_note,'')),v_actor)
  returning id into v_release_id;

  insert into public.staff_audit_log(actor_id,action,entity_type,entity_id,details)
  values(v_actor,'return_quarantine_released','return_request_items',p_return_item_id::text,
    jsonb_build_object('return_request_id',v_request.id,'release_id',v_release_id,
      'released_quantity',p_release_quantity,
      'total_released_quantity',v_item.quarantine_released_quantity+p_release_quantity,
      'remaining_quarantined_quantity',v_remaining-p_release_quantity,'note',btrim(coalesce(p_note,''))));

  return jsonb_build_object('success',true,'return_item_id',p_return_item_id,
    'release_id',v_release_id,'released_quantity',p_release_quantity,
    'remaining_quarantined_quantity',v_remaining-p_release_quantity);
end;
$$;
revoke all on function public.admin_release_quarantined_return_item(uuid,integer,text) from public,anon;
grant execute on function public.admin_release_quarantined_return_item(uuid,integer,text) to authenticated;
-- 20261204213000_restrict_return_item_cost_visibility
revoke select on public.return_request_items from authenticated;
grant select (
  id,
  return_request_id,
  product_name,
  claimed_quantity,
  inspected_quantity,
  disposition,
  quarantine_released_quantity
) on public.return_request_items to authenticated;

create or replace function public.get_return_inventory_finance_events()
returns table (
  id uuid,
  event_type text,
  event_at timestamptz,
  quantity bigint,
  amount_paise bigint
)
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null or not (
    exists(select 1 from public.staff_roles sr where sr.user_id=auth.uid() and sr.role='admin')
    or public.timora_has_staff_permission('view_profit_analytics')
  ) then
    raise exception 'Finance permission required';
  end if;

  return query
  select ri.id,'restocked'::text,ri.inspected_at,ri.inspected_quantity::bigint,
         (ri.inspected_quantity::bigint*ri.unit_cost_paise)::bigint
    from public.return_request_items ri
   where ri.disposition='restock' and ri.inspected_at is not null and ri.unit_cost_paise is not null
  union all
  select ri.id,'damaged'::text,ri.inspected_at,ri.inspected_quantity::bigint,
         (ri.inspected_quantity::bigint*ri.unit_cost_paise)::bigint
    from public.return_request_items ri
   where ri.disposition='damaged' and ri.inspected_at is not null and ri.unit_cost_paise is not null
  union all
  select q.id,'quarantine_released'::text,q.released_at,q.quantity::bigint,
         (q.quantity::bigint*q.unit_cost_paise)::bigint
    from public.return_quarantine_releases q
  union all
  select null::uuid,'quarantine_held'::text,null::timestamptz,
         coalesce(sum(greatest(ri.inspected_quantity-ri.quarantine_released_quantity,0)),0)::bigint,
         coalesce(sum(greatest(ri.inspected_quantity-ri.quarantine_released_quantity,0)::bigint*ri.unit_cost_paise),0)::bigint
    from public.return_request_items ri
   where ri.disposition='quarantine';
end;
$$;

revoke all on function public.get_return_inventory_finance_events() from public,anon;
grant execute on function public.get_return_inventory_finance_events() to authenticated;
-- 20261203190000_notify_customers_return_updates
-- Notify customers when Timora changes a return request decision or confirms a refund.
alter table public.customer_notifications
  drop constraint if exists customer_notifications_notification_type_check;
alter table public.customer_notifications
  add constraint customer_notifications_notification_type_check
  check (notification_type in (
    'order_placed','payment_confirmed','order_confirmed','order_processing','order_shipped',
    'order_delivered','order_cancelled','tracking_updated','price_drop','back_in_stock',
    'support_reply','task_assigned','task_submitted','task_approved','task_changes_requested',
    'return_update'
  ));

create or replace function private.notify_customer_return_status()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_order_code text := upper(left(replace(new.order_id::text, '-', ''), 8));
  v_status_label text := replace(new.status, '_', ' ');
  v_message text;
begin
  if tg_op <> 'UPDATE' or new.status is not distinct from old.status then
    return new;
  end if;

  if new.status = 'refunded' then
    v_message := 'Your refund of ₹' || to_char(new.refund_amount_paise / 100.0, 'FM999999990.00')
      || ' has been marked processed for order #' || v_order_code || '.';
  elsif new.status = 'rejected' then
    v_message := 'Timora has reviewed and declined the return request for order #' || v_order_code
      || '. Open Returns & customer care to review the latest update.';
  else
    v_message := 'Your return request for order #' || v_order_code || ' is now ' || v_status_label || '.';
  end if;

  insert into public.customer_notifications(
    customer_id, notification_type, title, message, href, dedupe_key
  )
  values (
    new.customer_id,
    'return_update',
    case when new.status = 'refunded' then 'Refund processed' else 'Return request updated' end,
    v_message,
    '/returns',
    'return-status:' || new.id::text || ':' || new.status
  )
  on conflict (dedupe_key) do nothing;

  return new;
end;
$$;

revoke all on function private.notify_customer_return_status() from public, anon, authenticated;
drop trigger if exists notify_customer_return_status on public.return_requests;
create trigger notify_customer_return_status
after update of status on public.return_requests
for each row execute function private.notify_customer_return_status();

-- Gateway fields are read-compatible only. No gateway initiation or reconciliation RPC installed.
alter table public.return_requests add column refund_gateway_status text check(refund_gateway_status in ('pending','processed','failed')), add column refund_gateway_refund_id text, add column refund_requested_amount_paise bigint;
revoke all on public.return_requests,public.return_request_staff_notes from public,anon,authenticated;
grant select on public.return_requests,public.return_request_staff_notes to authenticated;
revoke all on public.return_request_items,public.return_quarantine_releases from public,anon;
alter function public.set_return_request_updated_at() set search_path='';
alter function public.set_return_staff_note_updated_at() set search_path='';
revoke all on function public.set_return_request_updated_at(),public.set_return_staff_note_updated_at() from public,anon,authenticated;
alter function public.admin_update_return_request(uuid,text,bigint,text,text) set schema private;
revoke all on function private.admin_update_return_request(uuid,text,bigint,text,text) from public,anon,authenticated;
grant execute on function private.admin_update_return_request(uuid,text,bigint,text,text) to authenticated;
create function public.admin_update_return_request(p_return_request_id uuid,p_status text,p_refund_amount_paise bigint default null,p_refund_reference text default null,p_staff_note text default '') returns jsonb language sql security invoker set search_path='' as $$select private.admin_update_return_request(p_return_request_id,p_status,p_refund_amount_paise,p_refund_reference,p_staff_note)$$;
revoke all on function public.admin_update_return_request(uuid,text,bigint,text,text) from public,anon;
grant execute on function public.admin_update_return_request(uuid,text,bigint,text,text) to authenticated;
alter function public.create_customer_return_request(uuid,text,text,jsonb) set schema private;
revoke all on function private.create_customer_return_request(uuid,text,text,jsonb) from public,anon,authenticated;
grant execute on function private.create_customer_return_request(uuid,text,text,jsonb) to authenticated;
create function public.create_customer_return_request(p_order_id uuid,p_reason text,p_customer_note text,p_items jsonb) returns uuid language sql security invoker set search_path='' as $$select private.create_customer_return_request(p_order_id,p_reason,p_customer_note,p_items)$$;
revoke all on function public.create_customer_return_request(uuid,text,text,jsonb) from public,anon;
grant execute on function public.create_customer_return_request(uuid,text,text,jsonb) to authenticated;
alter function public.admin_inspect_return_item(uuid,text,integer,text) set schema private;
revoke all on function private.admin_inspect_return_item(uuid,text,integer,text) from public,anon,authenticated;
grant execute on function private.admin_inspect_return_item(uuid,text,integer,text) to authenticated;
create function public.admin_inspect_return_item(p_return_item_id uuid,p_disposition text,p_inspected_quantity integer,p_note text default '') returns jsonb language sql security invoker set search_path='' as $$select private.admin_inspect_return_item(p_return_item_id,p_disposition,p_inspected_quantity,p_note)$$;
revoke all on function public.admin_inspect_return_item(uuid,text,integer,text) from public,anon;
grant execute on function public.admin_inspect_return_item(uuid,text,integer,text) to authenticated;
alter function public.admin_release_quarantined_return_item(uuid,integer,text) set schema private;
revoke all on function private.admin_release_quarantined_return_item(uuid,integer,text) from public,anon,authenticated;
grant execute on function private.admin_release_quarantined_return_item(uuid,integer,text) to authenticated;
create function public.admin_release_quarantined_return_item(p_return_item_id uuid,p_release_quantity integer,p_note text default '') returns jsonb language sql security invoker set search_path='' as $$select private.admin_release_quarantined_return_item(p_return_item_id,p_release_quantity,p_note)$$;
revoke all on function public.admin_release_quarantined_return_item(uuid,integer,text) from public,anon;
grant execute on function public.admin_release_quarantined_return_item(uuid,integer,text) to authenticated;
alter function public.get_return_inventory_finance_events() set schema private;
revoke all on function private.get_return_inventory_finance_events() from public,anon,authenticated;
grant execute on function private.get_return_inventory_finance_events() to authenticated;
create function public.get_return_inventory_finance_events() returns table(id uuid,event_type text,event_at timestamptz,quantity bigint,amount_paise bigint) language sql security invoker set search_path='' as $$select * from private.get_return_inventory_finance_events()$$;
revoke all on function public.get_return_inventory_finance_events() from public,anon;
grant execute on function public.get_return_inventory_finance_events() to authenticated;
commit;