begin;
-- 20261203140518_add_staff_stock_adjustment_history
create table if not exists public.stock_movements (
  id uuid primary key default gen_random_uuid(),
  product_id uuid references public.products(id) on delete set null,
  product_name text not null,
  actor_id uuid references auth.users(id) on delete set null,
  actor_email text,
  previous_stock integer not null check (previous_stock >= 0),
  new_stock integer not null check (new_stock >= 0),
  change_quantity integer not null check (change_quantity <> 0),
  reason text not null check (char_length(reason) between 5 and 240),
  created_at timestamptz not null default now(),
  constraint stock_movements_quantity_consistent check (new_stock - previous_stock = change_quantity)
);

create index if not exists stock_movements_created_at_idx
  on public.stock_movements (created_at desc);
create index if not exists stock_movements_product_created_idx
  on public.stock_movements (product_id, created_at desc);

alter table public.stock_movements enable row level security;
revoke all on public.stock_movements from anon, authenticated;
grant select on public.stock_movements to authenticated;

drop policy if exists "Staff can read stock movement history" on public.stock_movements;
create policy "Staff can read stock movement history"
  on public.stock_movements
  for select
  to authenticated
  using (
    exists (
      select 1 from public.staff_roles sr
      where sr.user_id = (select auth.uid())
        and sr.role in ('admin', 'employee')
    )
  );

create or replace function public.adjust_product_stock(
  p_product_id uuid,
  p_new_stock integer,
  p_reason text
)
returns public.stock_movements
language plpgsql
security definer
set search_path = pg_catalog
as $$
declare
  v_actor_id uuid := auth.uid();
  v_product public.products%rowtype;
  v_movement public.stock_movements%rowtype;
  v_reason text := btrim(coalesce(p_reason, ''));
begin
  if v_actor_id is null then
    raise exception 'Authentication required';
  end if;

  if not exists (
    select 1 from public.staff_roles sr
    where sr.user_id = v_actor_id
      and sr.role in ('admin', 'employee')
  ) then
    raise exception 'Only authorized staff can adjust stock';
  end if;

  if p_new_stock is null or p_new_stock < 0 then
    raise exception 'Stock must be a whole number greater than or equal to zero';
  end if;

  if char_length(v_reason) < 5 or char_length(v_reason) > 240 then
    raise exception 'Enter an adjustment reason between 5 and 240 characters';
  end if;

  select * into v_product
  from public.products
  where id = p_product_id
  for update;

  if not found then
    raise exception 'Product not found';
  end if;

  if p_new_stock = v_product.stock then
    raise exception 'New stock must be different from current stock';
  end if;

  update public.products
  set stock = p_new_stock,
      updated_at = now()
  where id = p_product_id;

  insert into public.stock_movements (
    product_id, product_name, actor_id, actor_email,
    previous_stock, new_stock, change_quantity, reason
  )
  values (
    v_product.id, v_product.name, v_actor_id, auth.jwt() ->> 'email',
    v_product.stock, p_new_stock, p_new_stock - v_product.stock, v_reason
  )
  returning * into v_movement;

  return v_movement;
end;
$$;

revoke all on function public.adjust_product_stock(uuid, integer, text) from public, anon;
grant execute on function public.adjust_product_stock(uuid, integer, text) to authenticated;

-- 20261203140646_isolate_stock_adjustment_privileged_function
create schema if not exists private;
revoke all on schema private from public, anon;
grant usage on schema private to authenticated;

alter function public.adjust_product_stock(uuid, integer, text) set schema private;
revoke all on function private.adjust_product_stock(uuid, integer, text) from public, anon;
grant execute on function private.adjust_product_stock(uuid, integer, text) to authenticated;

create or replace function public.adjust_product_stock(
  p_product_id uuid,
  p_new_stock integer,
  p_reason text
)
returns public.stock_movements
language sql
security invoker
set search_path = pg_catalog
as $$
  select private.adjust_product_stock(p_product_id, p_new_stock, p_reason);
$$;

revoke all on function public.adjust_product_stock(uuid, integer, text) from public, anon;
grant execute on function public.adjust_product_stock(uuid, integer, text) to authenticated;

-- 20261203154000_audit_all_product_stock_movements
-- Centralize stock movement auditing for every product stock change.
-- The explicit staff adjustment RPC keeps its richer reason and writes its own row;
-- this trigger records order-driven/system stock changes without duplicating that row.
create or replace function private.capture_product_stock_movement()
returns trigger
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_reason text;
begin
  if new.stock is not distinct from old.stock then
    return new;
  end if;

  if coalesce(current_setting('timora.stock_movement_handled', true), 'false') = 'true' then
    return new;
  end if;

  v_reason := case
    when new.stock < old.stock then 'Stock reserved by checkout/order workflow'
    else 'Stock released or replenished by order/system workflow'
  end;

  insert into public.stock_movements (
    product_id, product_name, actor_id, actor_email,
    previous_stock, new_stock, change_quantity, reason
  ) values (
    new.id, new.name, auth.uid(), auth.jwt() ->> 'email',
    old.stock, new.stock, new.stock - old.stock, v_reason
  );

  return new;
end;
$function$;

drop trigger if exists capture_product_stock_movement on public.products;
create trigger capture_product_stock_movement
after update of stock on public.products
for each row
when (old.stock is distinct from new.stock)
execute function private.capture_product_stock_movement();

-- Avoid duplicate audit rows for staff adjustments, which already capture a required reason.
create or replace function private.adjust_product_stock(p_product_id uuid, p_new_stock integer, p_reason text)
returns public.stock_movements
language plpgsql
security definer
set search_path to 'pg_catalog'
as $function$
declare
  v_actor_id uuid := auth.uid();
  v_product public.products%rowtype;
  v_movement public.stock_movements%rowtype;
  v_reason text := btrim(coalesce(p_reason, ''));
begin
  if v_actor_id is null then
    raise exception 'Authentication required';
  end if;

  if not exists (
    select 1 from public.staff_roles sr
    where sr.user_id = v_actor_id and sr.role in ('admin', 'employee')
  ) then
    raise exception 'Only authorized staff can adjust stock';
  end if;

  if p_new_stock is null or p_new_stock < 0 then
    raise exception 'Stock must be a whole number greater than or equal to zero';
  end if;
  if char_length(v_reason) < 5 or char_length(v_reason) > 240 then
    raise exception 'Enter an adjustment reason between 5 and 240 characters';
  end if;

  select * into v_product
  from public.products where id = p_product_id for update;
  if not found then raise exception 'Product not found'; end if;
  if p_new_stock = v_product.stock then
    raise exception 'New stock must be different from current stock';
  end if;

  perform set_config('timora.stock_movement_handled', 'true', true);
  update public.products
  set stock = p_new_stock, updated_at = now()
  where id = p_product_id;

  insert into public.stock_movements (
    product_id, product_name, actor_id, actor_email,
    previous_stock, new_stock, change_quantity, reason
  ) values (
    v_product.id, v_product.name, v_actor_id, auth.jwt() ->> 'email',
    v_product.stock, p_new_stock, p_new_stock - v_product.stock, v_reason
  ) returning * into v_movement;

  perform set_config('timora.stock_movement_handled', 'false', true);
  return v_movement;
end;
$function$;

revoke all on function private.capture_product_stock_movement() from public, anon, authenticated;

-- 20261203210000_add_product_cost_tracking
-- Product acquisition costs stay in private staff tables; they are never added to the public products row.
create table if not exists public.product_costs (
  product_id uuid primary key references public.products(id) on delete cascade,
  unit_cost_paise bigint not null check (unit_cost_paise > 0),
  supplier_name text,
  supplier_sku text,
  updated_at timestamptz not null default now(),
  updated_by uuid not null references auth.users(id)
);

create table if not exists public.product_cost_history (
  id uuid primary key default gen_random_uuid(),
  product_id uuid not null references public.products(id) on delete cascade,
  previous_unit_cost_paise bigint,
  new_unit_cost_paise bigint not null check (new_unit_cost_paise > 0),
  previous_supplier_name text,
  new_supplier_name text,
  previous_supplier_sku text,
  new_supplier_sku text,
  note text not null check (char_length(btrim(note)) between 5 and 500),
  changed_by uuid not null references auth.users(id),
  created_at timestamptz not null default now()
);

alter table public.order_items
  add column if not exists unit_cost_paise bigint
  check (unit_cost_paise is null or unit_cost_paise > 0);

create index if not exists product_cost_history_product_created_idx
  on public.product_cost_history(product_id, created_at desc);
create index if not exists order_items_order_cost_idx
  on public.order_items(order_id) where unit_cost_paise is not null;

alter table public.product_costs enable row level security;
alter table public.product_cost_history enable row level security;

revoke all on public.product_costs from anon, authenticated;
revoke all on public.product_cost_history from anon, authenticated;
grant select on public.product_costs to authenticated;
grant select on public.product_cost_history to authenticated;

drop policy if exists "Authorized staff can read product costs" on public.product_costs;
create policy "Authorized staff can read product costs"
on public.product_costs for select to authenticated
using (public.timora_has_staff_permission('view_profit_analytics'));

drop policy if exists "Authorized staff can read product cost history" on public.product_cost_history;
create policy "Authorized staff can read product cost history"
on public.product_cost_history for select to authenticated
using (public.timora_has_staff_permission('view_profit_analytics'));

create or replace function public.admin_set_product_cost(
  p_product_id uuid,
  p_unit_cost_paise bigint,
  p_supplier_name text,
  p_supplier_sku text,
  p_note text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor uuid := auth.uid();
  v_old public.product_costs%rowtype;
  v_product_name text;
  v_supplier text := nullif(btrim(p_supplier_name), '');
  v_sku text := nullif(btrim(p_supplier_sku), '');
begin
  if v_actor is null or not exists (
    select 1 from public.staff_roles sr
    where sr.user_id = v_actor and sr.role = 'admin'
  ) then raise exception 'only an administrator can change product acquisition costs'; end if;
  if p_product_id is null or p_unit_cost_paise is null or p_unit_cost_paise <= 0 then
    raise exception 'product and positive unit acquisition cost are required';
  end if;
  if p_unit_cost_paise > 100000000000 then raise exception 'unit acquisition cost is outside the supported range'; end if;
  if char_length(coalesce(p_supplier_name, '')) > 120 or char_length(coalesce(p_supplier_sku, '')) > 100 then
    raise exception 'supplier details are too long';
  end if;
  if p_note is null or char_length(btrim(p_note)) not between 5 and 500 then
    raise exception 'enter a cost-change reason between 5 and 500 characters';
  end if;

  select p.name into v_product_name from public.products p where p.id = p_product_id for update;
  if not found then raise exception 'product not found'; end if;

  select * into v_old from public.product_costs pc where pc.product_id = p_product_id for update;

  if found and v_old.unit_cost_paise = p_unit_cost_paise
     and v_old.supplier_name is not distinct from v_supplier
     and v_old.supplier_sku is not distinct from v_sku then
    raise exception 'new cost and supplier details are unchanged';
  end if;

  insert into public.product_cost_history(
    product_id, previous_unit_cost_paise, new_unit_cost_paise,
    previous_supplier_name, new_supplier_name, previous_supplier_sku, new_supplier_sku,
    note, changed_by
  ) values (
    p_product_id, v_old.unit_cost_paise, p_unit_cost_paise,
    v_old.supplier_name, v_supplier, v_old.supplier_sku, v_sku,
    btrim(p_note), v_actor
  );

  insert into public.product_costs(product_id, unit_cost_paise, supplier_name, supplier_sku, updated_at, updated_by)
  values (p_product_id, p_unit_cost_paise, v_supplier, v_sku, now(), v_actor)
  on conflict (product_id) do update
    set unit_cost_paise = excluded.unit_cost_paise,
        supplier_name = excluded.supplier_name,
        supplier_sku = excluded.supplier_sku,
        updated_at = excluded.updated_at,
        updated_by = excluded.updated_by;

  insert into public.staff_audit_log(actor_id, action, entity_type, entity_id, details)
  values (
    v_actor, 'product_acquisition_cost_updated', 'products', p_product_id::text,
    jsonb_build_object(
      'product_name', v_product_name,
      'previous_unit_cost_paise', v_old.unit_cost_paise,
      'new_unit_cost_paise', p_unit_cost_paise,
      'supplier_name', v_supplier,
      'supplier_sku', v_sku,
      'note', btrim(p_note)
    )
  );

  return jsonb_build_object('success', true, 'product_id', p_product_id, 'unit_cost_paise', p_unit_cost_paise);
end;
$$;

revoke all on function public.admin_set_product_cost(uuid,bigint,text,text,text) from public, anon;
grant execute on function public.admin_set_product_cost(uuid,bigint,text,text,text) to authenticated;

create or replace function private.snapshot_order_item_unit_cost()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  select pc.unit_cost_paise
    into new.unit_cost_paise
    from public.product_costs pc
   where pc.product_id = new.product_id::uuid;
  return new;
end;
$$;

revoke all on function private.snapshot_order_item_unit_cost() from public, anon, authenticated;
drop trigger if exists snapshot_order_item_unit_cost on public.order_items;
create trigger snapshot_order_item_unit_cost
before insert on public.order_items
for each row execute function private.snapshot_order_item_unit_cost();

drop policy if exists "Authorized staff can read order item cost snapshots" on public.order_items;
create policy "Authorized staff can read order item cost snapshots"
on public.order_items for select to authenticated
using (public.timora_has_staff_permission('view_profit_analytics'));

-- 20261203211000_preserve_product_cost_audit_history
-- Preserve cost audit history even if a catalogue product is later deleted.
alter table public.product_cost_history
  drop constraint if exists product_cost_history_product_id_fkey;
alter table public.product_cost_history
  add column if not exists product_name text;
update public.product_cost_history h
   set product_name = coalesce(p.name, 'Deleted product')
  from public.products p
 where p.id = h.product_id and h.product_name is null;
update public.product_cost_history
   set product_name = 'Deleted product'
 where product_name is null;
alter table public.product_cost_history
  alter column product_name set not null;

create or replace function public.admin_set_product_cost(
  p_product_id uuid,
  p_unit_cost_paise bigint,
  p_supplier_name text,
  p_supplier_sku text,
  p_note text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor uuid := auth.uid();
  v_old public.product_costs%rowtype;
  v_product_name text;
  v_supplier text := nullif(btrim(p_supplier_name), '');
  v_sku text := nullif(btrim(p_supplier_sku), '');
begin
  if v_actor is null or not exists (
    select 1 from public.staff_roles sr
    where sr.user_id = v_actor and sr.role = 'admin'
  ) then raise exception 'only an administrator can change product acquisition costs'; end if;
  if p_product_id is null or p_unit_cost_paise is null or p_unit_cost_paise <= 0 then
    raise exception 'product and positive unit acquisition cost are required';
  end if;
  if p_unit_cost_paise > 100000000000 then raise exception 'unit acquisition cost is outside the supported range'; end if;
  if char_length(coalesce(p_supplier_name, '')) > 120 or char_length(coalesce(p_supplier_sku, '')) > 100 then
    raise exception 'supplier details are too long';
  end if;
  if p_note is null or char_length(btrim(p_note)) not between 5 and 500 then
    raise exception 'enter a cost-change reason between 5 and 500 characters';
  end if;

  select p.name into v_product_name from public.products p where p.id = p_product_id for update;
  if not found then raise exception 'product not found'; end if;

  select * into v_old from public.product_costs pc where pc.product_id = p_product_id for update;
  if found and v_old.unit_cost_paise = p_unit_cost_paise
     and v_old.supplier_name is not distinct from v_supplier
     and v_old.supplier_sku is not distinct from v_sku then
    raise exception 'new cost and supplier details are unchanged';
  end if;

  insert into public.product_cost_history(
    product_id, product_name, previous_unit_cost_paise, new_unit_cost_paise,
    previous_supplier_name, new_supplier_name, previous_supplier_sku, new_supplier_sku,
    note, changed_by
  ) values (
    p_product_id, v_product_name, v_old.unit_cost_paise, p_unit_cost_paise,
    v_old.supplier_name, v_supplier, v_old.supplier_sku, v_sku,
    btrim(p_note), v_actor
  );

  insert into public.product_costs(product_id, unit_cost_paise, supplier_name, supplier_sku, updated_at, updated_by)
  values (p_product_id, p_unit_cost_paise, v_supplier, v_sku, now(), v_actor)
  on conflict (product_id) do update
    set unit_cost_paise = excluded.unit_cost_paise,
        supplier_name = excluded.supplier_name,
        supplier_sku = excluded.supplier_sku,
        updated_at = excluded.updated_at,
        updated_by = excluded.updated_by;

  insert into public.staff_audit_log(actor_id, action, entity_type, entity_id, details)
  values (
    v_actor, 'product_acquisition_cost_updated', 'products', p_product_id::text,
    jsonb_build_object(
      'product_name', v_product_name,
      'previous_unit_cost_paise', v_old.unit_cost_paise,
      'new_unit_cost_paise', p_unit_cost_paise,
      'supplier_name', v_supplier,
      'supplier_sku', v_sku,
      'note', btrim(p_note)
    )
  );

  return jsonb_build_object('success', true, 'product_id', p_product_id, 'unit_cost_paise', p_unit_cost_paise);
end;
$$;

revoke all on function public.admin_set_product_cost(uuid,bigint,text,text,text) from public, anon;
grant execute on function public.admin_set_product_cost(uuid,bigint,text,text,text) to authenticated;

-- 20261203212000_isolate_order_item_cost_snapshots
-- Keep acquisition-cost snapshots out of customer-readable order_items.
-- Customers can read their own order_items; a private companion table prevents
-- SELECT * from exposing Timora's supplier costs.
create table if not exists public.order_item_cost_snapshots (
  order_item_id uuid primary key references public.order_items(id) on delete cascade,
  order_id uuid not null references public.orders(id) on delete cascade,
  product_id text not null,
  quantity integer not null check (quantity > 0),
  unit_cost_paise bigint not null check (unit_cost_paise > 0),
  snapshot_at timestamptz not null default now()
);

insert into public.order_item_cost_snapshots(order_item_id, order_id, product_id, quantity, unit_cost_paise)
select oi.id, oi.order_id, oi.product_id, oi.quantity, oi.unit_cost_paise
  from public.order_items oi
 where oi.unit_cost_paise is not null
on conflict (order_item_id) do nothing;

create index if not exists order_item_cost_snapshots_order_idx
  on public.order_item_cost_snapshots(order_id);

alter table public.order_item_cost_snapshots enable row level security;
revoke all on public.order_item_cost_snapshots from anon, authenticated;
grant select on public.order_item_cost_snapshots to authenticated;

drop policy if exists "Authorized staff can read order item cost snapshots" on public.order_items;
drop policy if exists "Authorized staff can read private order item cost snapshots" on public.order_item_cost_snapshots;
create policy "Authorized staff can read private order item cost snapshots"
on public.order_item_cost_snapshots for select to authenticated
using (public.timora_has_staff_permission('view_profit_analytics'));

create or replace function private.snapshot_order_item_unit_cost()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_unit_cost_paise bigint;
begin
  select pc.unit_cost_paise into v_unit_cost_paise
    from public.product_costs pc
   where pc.product_id = new.product_id::uuid;

  if v_unit_cost_paise is not null then
    insert into public.order_item_cost_snapshots(
      order_item_id, order_id, product_id, quantity, unit_cost_paise
    ) values (
      new.id, new.order_id, new.product_id, new.quantity, v_unit_cost_paise
    )
    on conflict (order_item_id) do nothing;
  end if;
  return new;
end;
$$;

revoke all on function private.snapshot_order_item_unit_cost() from public, anon, authenticated;
drop trigger if exists snapshot_order_item_unit_cost on public.order_items;
create trigger snapshot_order_item_unit_cost
after insert on public.order_items
for each row execute function private.snapshot_order_item_unit_cost();

alter table public.order_items drop column if exists unit_cost_paise;

-- 20261203220000_add_supplier_receipts_and_fifo_batches
create table if not exists public.purchase_receipts (
  id uuid primary key default gen_random_uuid(),
  supplier_name text not null check (char_length(btrim(supplier_name)) between 2 and 120),
  invoice_number text,
  received_on date not null,
  freight_paise bigint not null default 0 check (freight_paise >= 0),
  other_costs_paise bigint not null default 0 check (other_costs_paise >= 0),
  goods_subtotal_paise bigint not null check (goods_subtotal_paise > 0),
  landed_total_paise bigint not null check (landed_total_paise >= goods_subtotal_paise),
  notes text,
  received_by uuid not null references auth.users(id),
  received_at timestamptz not null default now(),
  created_at timestamptz not null default now()
);

create unique index if not exists purchase_receipts_supplier_invoice_uidx
  on public.purchase_receipts (lower(supplier_name), lower(invoice_number))
  where invoice_number is not null and btrim(invoice_number) <> '';
create index if not exists purchase_receipts_received_on_idx
  on public.purchase_receipts(received_on desc, received_at desc);

create table if not exists public.purchase_receipt_items (
  id uuid primary key default gen_random_uuid(),
  receipt_id uuid not null references public.purchase_receipts(id) on delete restrict,
  product_id uuid references public.products(id) on delete set null,
  product_name text not null,
  supplier_sku text,
  quantity_received integer not null check (quantity_received > 0),
  quantity_remaining integer not null check (quantity_remaining >= 0 and quantity_remaining <= quantity_received),
  unit_cost_paise bigint not null check (unit_cost_paise > 0),
  line_subtotal_paise bigint not null check (line_subtotal_paise > 0),
  allocated_extra_cost_paise bigint not null default 0 check (allocated_extra_cost_paise >= 0),
  landed_unit_cost_paise bigint not null check (landed_unit_cost_paise > 0),
  line_landed_cost_paise bigint not null check (line_landed_cost_paise > 0),
  created_at timestamptz not null default now()
);
create index if not exists purchase_receipt_items_fifo_idx
  on public.purchase_receipt_items(product_id, created_at, id)
  where quantity_remaining > 0;
create index if not exists purchase_receipt_items_receipt_idx
  on public.purchase_receipt_items(receipt_id, created_at);

create table if not exists public.inventory_batch_allocations (
  id uuid primary key default gen_random_uuid(),
  order_item_id uuid not null references public.order_items(id) on delete cascade,
  receipt_item_id uuid references public.purchase_receipt_items(id) on delete set null,
  source_type text not null check (source_type in ('receipt_batch', 'opening_balance')),
  quantity integer not null check (quantity > 0),
  unit_cost_paise bigint not null check (unit_cost_paise > 0),
  allocated_at timestamptz not null default now(),
  check (
    (source_type = 'receipt_batch' and receipt_item_id is not null)
    or (source_type = 'opening_balance' and receipt_item_id is null)
  )
);
create index if not exists inventory_batch_allocations_order_item_idx
  on public.inventory_batch_allocations(order_item_id);

alter table public.order_item_cost_snapshots
  add column if not exists costed_quantity integer not null default 0
  check (costed_quantity >= 0 and costed_quantity <= quantity);
update public.order_item_cost_snapshots
   set costed_quantity = quantity
 where costed_quantity = 0;

alter table public.purchase_receipts enable row level security;
alter table public.purchase_receipt_items enable row level security;
alter table public.inventory_batch_allocations enable row level security;
revoke all on public.purchase_receipts, public.purchase_receipt_items, public.inventory_batch_allocations from anon, authenticated;
grant select on public.purchase_receipts, public.purchase_receipt_items, public.inventory_batch_allocations to authenticated;

drop policy if exists "Authorized staff can read purchase receipts" on public.purchase_receipts;
create policy "Authorized staff can read purchase receipts"
on public.purchase_receipts for select to authenticated
using (public.timora_has_staff_permission('view_profit_analytics'));

drop policy if exists "Authorized staff can read purchase receipt items" on public.purchase_receipt_items;
create policy "Authorized staff can read purchase receipt items"
on public.purchase_receipt_items for select to authenticated
using (public.timora_has_staff_permission('view_profit_analytics'));

drop policy if exists "Authorized staff can read inventory batch allocations" on public.inventory_batch_allocations;
create policy "Authorized staff can read inventory batch allocations"
on public.inventory_batch_allocations for select to authenticated
using (public.timora_has_staff_permission('view_profit_analytics'));

create or replace function public.admin_receive_purchase_receipt(
  p_supplier_name text,
  p_invoice_number text,
  p_received_on date,
  p_freight_paise bigint,
  p_other_costs_paise bigint,
  p_notes text,
  p_items jsonb
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor uuid := auth.uid();
  v_supplier text := nullif(btrim(p_supplier_name), '');
  v_invoice text := nullif(btrim(p_invoice_number), '');
  v_receipt_id uuid;
  v_item jsonb;
  v_product public.products%rowtype;
  v_old_cost public.product_costs%rowtype;
  v_receipt_item_id uuid;
  v_qty integer;
  v_unit_cost bigint;
  v_goods_subtotal bigint := 0;
  v_overhead bigint := coalesce(p_freight_paise, 0) + coalesce(p_other_costs_paise, 0);
  v_new_cost bigint;
  v_note text;
  v_email text := auth.jwt() ->> 'email';
begin
  if v_actor is null or not exists (
    select 1 from public.staff_roles sr
     where sr.user_id = v_actor and sr.role = 'admin'
  ) then
    raise exception 'Only an administrator can receive supplier stock';
  end if;

  if v_supplier is null or char_length(v_supplier) not between 2 and 120 then
    raise exception 'Enter a valid supplier name';
  end if;
  if p_received_on is null or p_received_on > current_date then
    raise exception 'Enter a valid receipt date';
  end if;
  if p_freight_paise is null or p_freight_paise < 0
     or p_other_costs_paise is null or p_other_costs_paise < 0
     or v_overhead > 100000000000 then
    raise exception 'Freight and additional costs must be non-negative valid amounts';
  end if;
  if char_length(coalesce(p_invoice_number, '')) > 120
     or char_length(coalesce(p_notes, '')) > 500 then
    raise exception 'Supplier invoice or notes are too long';
  end if;
  if p_items is null or jsonb_typeof(p_items) <> 'array'
     or jsonb_array_length(p_items) < 1
     or jsonb_array_length(p_items) > 100 then
    raise exception 'A receipt must contain between 1 and 100 product lines';
  end if;
  if (select count(*) from jsonb_array_elements(p_items))
     <> (select count(distinct (value->>'productId')::uuid) from jsonb_array_elements(p_items)) then
    raise exception 'A product can appear only once per receipt';
  end if;

  for v_item in
    select value from jsonb_array_elements(p_items)
    order by (value->>'productId')::uuid
  loop
    if coalesce(v_item->>'quantity', '') !~ '^[0-9]+$'
       or coalesce(v_item->>'unitCostPaise', '') !~ '^[0-9]+$' then
      raise exception 'Each receipt line needs a whole quantity and unit cost in paise';
    end if;
    v_qty := (v_item->>'quantity')::integer;
    v_unit_cost := (v_item->>'unitCostPaise')::bigint;
    if v_qty < 1 or v_qty > 100000 or v_unit_cost < 1 or v_unit_cost > 100000000000 then
      raise exception 'Receipt quantity or unit cost is outside the supported range';
    end if;
    if char_length(coalesce(v_item->>'supplierSku', '')) > 100 then
      raise exception 'Supplier SKU is too long';
    end if;
    select * into v_product from public.products p
     where p.id = (v_item->>'productId')::uuid
     for update;
    if not found then raise exception 'A selected product no longer exists'; end if;
    if v_product.stock::bigint + v_qty > 2147483647 then
      raise exception 'Received quantity exceeds the supported stock range';
    end if;
    v_goods_subtotal := v_goods_subtotal + v_qty::bigint * v_unit_cost;
    if v_goods_subtotal > 100000000000000 then
      raise exception 'Receipt goods subtotal is outside the supported range';
    end if;
  end loop;

  insert into public.purchase_receipts(
    supplier_name, invoice_number, received_on, freight_paise, other_costs_paise,
    goods_subtotal_paise, landed_total_paise, notes, received_by
  ) values (
    v_supplier, v_invoice, p_received_on, v_overhead - coalesce(p_other_costs_paise, 0),
    p_other_costs_paise, v_goods_subtotal, v_goods_subtotal + v_overhead,
    nullif(btrim(p_notes), ''), v_actor
  ) returning id into v_receipt_id;

  for v_item in
    select value from jsonb_array_elements(p_items)
    order by (value->>'productId')::uuid
  loop
    v_qty := (v_item->>'quantity')::integer;
    v_unit_cost := (v_item->>'unitCostPaise')::bigint;
    select p.* into v_product from public.products p
     where p.id = (v_item->>'productId')::uuid;
    insert into public.purchase_receipt_items(
      receipt_id, product_id, product_name, supplier_sku, quantity_received,
      quantity_remaining, unit_cost_paise, line_subtotal_paise,
      allocated_extra_cost_paise, landed_unit_cost_paise, line_landed_cost_paise
    ) values (
      v_receipt_id, v_product.id, v_product.name,
      nullif(btrim(v_item->>'supplierSku'), ''), v_qty, v_qty,
      v_unit_cost, v_qty::bigint * v_unit_cost, 0, v_unit_cost, v_qty::bigint * v_unit_cost
    );
  end loop;

  with base as (
    select ri.id, ri.line_subtotal_paise,
           floor(v_overhead::numeric * ri.line_subtotal_paise / v_goods_subtotal)::bigint allocated,
           row_number() over (order by ri.id) rn,
           sum(floor(v_overhead::numeric * ri.line_subtotal_paise / v_goods_subtotal)::bigint) over () allocated_sum
      from public.purchase_receipt_items ri
     where ri.receipt_id = v_receipt_id
  ),
  final_allocations as (
    select id, line_subtotal_paise,
           allocated + case when rn = 1 then v_overhead - allocated_sum else 0 end extra
      from base
  )
  update public.purchase_receipt_items ri
     set allocated_extra_cost_paise = fa.extra,
         line_landed_cost_paise = ri.line_subtotal_paise + fa.extra,
         landed_unit_cost_paise = greatest(1, round((ri.line_subtotal_paise + fa.extra)::numeric / ri.quantity_received)::bigint)
    from final_allocations fa
   where ri.id = fa.id;

  v_note := 'Supplier receipt ' || coalesce(v_invoice, v_receipt_id::text) || ' landed unit cost';
  for v_item in
    select jsonb_build_object('productId', ri.product_id, 'quantity', ri.quantity_received)
      from public.purchase_receipt_items ri
     where ri.receipt_id = v_receipt_id
     order by ri.product_id
  loop
    select * into v_product from public.products p
     where p.id = (v_item->>'productId')::uuid
     for update;
    select * into v_old_cost from public.product_costs pc
     where pc.product_id = v_product.id
     for update;

    select ri.quantity_received, ri.landed_unit_cost_paise
      into v_qty, v_unit_cost
      from public.purchase_receipt_items ri
     where ri.receipt_id = v_receipt_id and ri.product_id = v_product.id;

    if v_product.stock > 0 and v_old_cost.unit_cost_paise is not null then
      v_new_cost := round(
        (v_product.stock::numeric * v_old_cost.unit_cost_paise
         + v_qty::numeric * v_unit_cost)
        / (v_product.stock::numeric + v_qty::numeric)
      )::bigint;
    else
      v_new_cost := v_unit_cost;
    end if;

    insert into public.product_cost_history(
      product_id, product_name, previous_unit_cost_paise, new_unit_cost_paise,
      previous_supplier_name, new_supplier_name, previous_supplier_sku, new_supplier_sku,
      note, changed_by
    ) values (
      v_product.id, v_product.name, v_old_cost.unit_cost_paise, v_new_cost,
      v_old_cost.supplier_name,
      case when v_old_cost.supplier_name is null or v_old_cost.supplier_name = v_supplier
           then v_supplier else 'Multiple suppliers' end,
      v_old_cost.supplier_sku, nullif((
        select ri.supplier_sku from public.purchase_receipt_items ri
         where ri.receipt_id = v_receipt_id and ri.product_id = v_product.id
      ), ''),
      v_note, v_actor
    );

    insert into public.product_costs(product_id, unit_cost_paise, supplier_name, supplier_sku, updated_at, updated_by)
    values (
      v_product.id, v_new_cost,
      case when v_old_cost.supplier_name is null or v_old_cost.supplier_name = v_supplier
           then v_supplier else 'Multiple suppliers' end,
      nullif((
        select ri.supplier_sku from public.purchase_receipt_items ri
         where ri.receipt_id = v_receipt_id and ri.product_id = v_product.id
      ), ''),
      now(), v_actor
    )
    on conflict (product_id) do update
      set unit_cost_paise = excluded.unit_cost_paise,
          supplier_name = excluded.supplier_name,
          supplier_sku = excluded.supplier_sku,
          updated_at = excluded.updated_at,
          updated_by = excluded.updated_by;

    perform set_config('timora.stock_movement_handled', 'true', true);
    update public.products
       set stock = stock + v_qty, updated_at = now()
     where id = v_product.id;
    insert into public.stock_movements(
      product_id, product_name, actor_id, actor_email, previous_stock, new_stock,
      change_quantity, reason
    ) values (
      v_product.id, v_product.name, v_actor, v_email,
      v_product.stock, v_product.stock + v_qty, v_qty,
      left('Supplier receipt ' || coalesce(v_invoice, v_receipt_id::text), 240)
    );
    perform set_config('timora.stock_movement_handled', 'false', true);
  end loop;

  insert into public.staff_audit_log(actor_id, action, entity_type, entity_id, details)
  values (
    v_actor, 'supplier_purchase_receipt_received', 'purchase_receipts', v_receipt_id::text,
    jsonb_build_object(
      'supplier_name', v_supplier, 'invoice_number', v_invoice,
      'received_on', p_received_on, 'goods_subtotal_paise', v_goods_subtotal,
      'freight_paise', p_freight_paise, 'other_costs_paise', p_other_costs_paise,
      'landed_total_paise', v_goods_subtotal + v_overhead,
      'line_count', jsonb_array_length(p_items)
    )
  );

  return v_receipt_id;
end;
$$;

revoke all on function public.admin_receive_purchase_receipt(text,text,date,bigint,bigint,text,jsonb) from public, anon;
grant execute on function public.admin_receive_purchase_receipt(text,text,date,bigint,bigint,text,jsonb) to authenticated;

create or replace function private.snapshot_order_item_unit_cost()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_remaining integer := new.quantity;
  v_take integer;
  v_batch record;
  v_fallback_cost bigint;
  v_total_cost numeric := 0;
  v_costed_quantity integer := 0;
begin
  for v_batch in
    select ri.id, ri.quantity_remaining, ri.landed_unit_cost_paise
      from public.purchase_receipt_items ri
      join public.purchase_receipts pr on pr.id = ri.receipt_id
     where ri.product_id = new.product_id and ri.quantity_remaining > 0
     order by pr.received_on asc, pr.received_at asc, ri.id asc
     for update of ri
  loop
    exit when v_remaining = 0;
    v_take := least(v_remaining, v_batch.quantity_remaining);
    update public.purchase_receipt_items
       set quantity_remaining = quantity_remaining - v_take
     where id = v_batch.id;

    insert into public.inventory_batch_allocations(
      order_item_id, receipt_item_id, source_type, quantity, unit_cost_paise
    ) values (
      new.id, v_batch.id, 'receipt_batch', v_take, v_batch.landed_unit_cost_paise
    );
    v_total_cost := v_total_cost + v_take::numeric * v_batch.landed_unit_cost_paise;
    v_costed_quantity := v_costed_quantity + v_take;
    v_remaining := v_remaining - v_take;
  end loop;

  if v_remaining > 0 then
    select pc.unit_cost_paise into v_fallback_cost
      from public.product_costs pc
     where pc.product_id = new.product_id;
    if v_fallback_cost is not null then
      insert into public.inventory_batch_allocations(
        order_item_id, receipt_item_id, source_type, quantity, unit_cost_paise
      ) values (
        new.id, null, 'opening_balance', v_remaining, v_fallback_cost
      );
      v_total_cost := v_total_cost + v_remaining::numeric * v_fallback_cost;
      v_costed_quantity := v_costed_quantity + v_remaining;
    end if;
  end if;

  if v_costed_quantity > 0 then
    insert into public.order_item_cost_snapshots(
      order_item_id, order_id, product_id, quantity, costed_quantity, unit_cost_paise
    ) values (
      new.id, new.order_id, new.product_id::text, new.quantity, v_costed_quantity,
      round(v_total_cost / v_costed_quantity)::bigint
    )
    on conflict (order_item_id) do nothing;
  end if;

  return new;
end;
$$;

revoke all on function private.snapshot_order_item_unit_cost() from public, anon, authenticated;
drop trigger if exists snapshot_order_item_unit_cost on public.order_items;
create trigger snapshot_order_item_unit_cost
after insert on public.order_items
for each row execute function private.snapshot_order_item_unit_cost();

-- 20261203223000_restore_fifo_batches_on_order_release_and_adjustment
alter table public.purchase_receipt_items
  alter column receipt_id drop not null,
  add column if not exists batch_source text not null default 'supplier_receipt'
    check (batch_source in ('supplier_receipt', 'stock_adjustment', 'order_release')),
  add column if not exists source_reference text;

alter table public.purchase_receipt_items
  drop constraint if exists purchase_receipt_items_source_reference_check;
alter table public.purchase_receipt_items
  add constraint purchase_receipt_items_source_reference_check
  check (source_reference is null or char_length(source_reference) <= 240);

alter table public.purchase_receipt_items
  drop constraint if exists purchase_receipt_items_batch_source_receipt_check;
alter table public.purchase_receipt_items
  add constraint purchase_receipt_items_batch_source_receipt_check
  check (
    (batch_source = 'supplier_receipt' and receipt_id is not null)
    or (batch_source in ('stock_adjustment', 'order_release') and receipt_id is null)
  );

alter table public.inventory_batch_allocations
  add column if not exists restored_at timestamptz;

create or replace function private.snapshot_order_item_unit_cost()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_remaining integer := new.quantity;
  v_take integer;
  v_batch record;
  v_fallback_cost bigint;
  v_total_cost numeric := 0;
  v_costed_quantity integer := 0;
begin
  for v_batch in
    select ri.id, ri.quantity_remaining, ri.landed_unit_cost_paise
      from public.purchase_receipt_items ri
      left join public.purchase_receipts pr on pr.id = ri.receipt_id
     where ri.product_id = new.product_id::uuid
       and ri.quantity_remaining > 0
     order by coalesce(pr.received_on, ri.created_at::date) asc,
              coalesce(pr.received_at, ri.created_at) asc, ri.id asc
     for update of ri
  loop
    exit when v_remaining = 0;
    v_take := least(v_remaining, v_batch.quantity_remaining);
    update public.purchase_receipt_items
       set quantity_remaining = quantity_remaining - v_take
     where id = v_batch.id;

    insert into public.inventory_batch_allocations(
      order_item_id, receipt_item_id, source_type, quantity, unit_cost_paise
    ) values (
      new.id, v_batch.id, 'receipt_batch', v_take, v_batch.landed_unit_cost_paise
    );
    v_total_cost := v_total_cost + v_take::numeric * v_batch.landed_unit_cost_paise;
    v_costed_quantity := v_costed_quantity + v_take;
    v_remaining := v_remaining - v_take;
  end loop;

  if v_remaining > 0 then
    select pc.unit_cost_paise into v_fallback_cost
      from public.product_costs pc
     where pc.product_id = new.product_id::uuid;
    if v_fallback_cost is not null then
      insert into public.inventory_batch_allocations(
        order_item_id, receipt_item_id, source_type, quantity, unit_cost_paise
      ) values (
        new.id, null, 'opening_balance', v_remaining, v_fallback_cost
      );
      v_total_cost := v_total_cost + v_remaining::numeric * v_fallback_cost;
      v_costed_quantity := v_costed_quantity + v_remaining;
    end if;
  end if;

  if v_costed_quantity > 0 then
    insert into public.order_item_cost_snapshots(
      order_item_id, order_id, product_id, quantity, costed_quantity, unit_cost_paise
    ) values (
      new.id, new.order_id, new.product_id::text, new.quantity, v_costed_quantity,
      round(v_total_cost / v_costed_quantity)::bigint
    )
    on conflict (order_item_id) do nothing;
  end if;

  return new;
end;
$$;

revoke all on function private.snapshot_order_item_unit_cost() from public, anon, authenticated;
drop trigger if exists snapshot_order_item_unit_cost on public.order_items;
create trigger snapshot_order_item_unit_cost
after insert on public.order_items
for each row execute function private.snapshot_order_item_unit_cost();

create or replace function private.restore_order_item_inventory_batches(p_order_item_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_allocation record;
  v_item record;
  v_product_id uuid;
begin
  select oi.product_id, oi.product_name
    into v_item
    from public.order_items oi
   where oi.id = p_order_item_id;
  if not found then return; end if;

  for v_allocation in
    select a.id, a.receipt_item_id, a.source_type, a.quantity, a.unit_cost_paise
      from public.inventory_batch_allocations a
     where a.order_item_id = p_order_item_id
       and a.restored_at is null
     order by a.allocated_at, a.id
     for update
  loop
    if v_allocation.receipt_item_id is not null then
      update public.purchase_receipt_items
         set quantity_remaining = least(quantity_received, quantity_remaining + v_allocation.quantity)
       where id = v_allocation.receipt_item_id;
    elsif v_item.product_id::text ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
      v_product_id := v_item.product_id::uuid;
      if exists (select 1 from public.products p where p.id = v_product_id) then
        insert into public.purchase_receipt_items(
          receipt_id, product_id, product_name, quantity_received, quantity_remaining,
          unit_cost_paise, line_subtotal_paise, allocated_extra_cost_paise,
          landed_unit_cost_paise, line_landed_cost_paise, batch_source, source_reference
        ) values (
          null, v_product_id, v_item.product_name, v_allocation.quantity, v_allocation.quantity,
          v_allocation.unit_cost_paise,
          v_allocation.quantity::bigint * v_allocation.unit_cost_paise,
          0, v_allocation.unit_cost_paise,
          v_allocation.quantity::bigint * v_allocation.unit_cost_paise,
          'order_release', 'Restored from cancelled order item ' || p_order_item_id::text
        );
      end if;
    end if;

    update public.inventory_batch_allocations
       set restored_at = now()
     where id = v_allocation.id;
  end loop;
end;
$$;

revoke all on function private.restore_order_item_inventory_batches(uuid) from public, anon, authenticated;

create or replace function private.restore_cancelled_order_inventory_batches()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_item record;
begin
  if old.order_status is distinct from 'cancelled'
     and new.order_status = 'cancelled'
     and old.payment_status = 'pending' then
    for v_item in
      select oi.id from public.order_items oi
       where oi.order_id = new.id
       order by oi.id
    loop
      perform private.restore_order_item_inventory_batches(v_item.id);
    end loop;
  end if;
  return new;
end;
$$;

revoke all on function private.restore_cancelled_order_inventory_batches() from public, anon, authenticated;
drop trigger if exists restore_cancelled_order_inventory_batches on public.orders;
create trigger restore_cancelled_order_inventory_batches
after update of order_status on public.orders
for each row execute function private.restore_cancelled_order_inventory_batches();

create or replace function private.restore_batches_before_pending_order_item_delete()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if exists (
    select 1 from public.orders o
     where o.id = old.order_id
       and o.order_status = 'pending_payment'
       and o.payment_status = 'pending'
       and coalesce(o.payment_provider, '') <> 'razorpay'
  ) then
    perform private.restore_order_item_inventory_batches(old.id);
  end if;
  return old;
end;
$$;

revoke all on function private.restore_batches_before_pending_order_item_delete() from public, anon, authenticated;
drop trigger if exists restore_batches_before_pending_order_item_delete on public.order_items;
create trigger restore_batches_before_pending_order_item_delete
before delete on public.order_items
for each row execute function private.restore_batches_before_pending_order_item_delete();

create or replace function private.adjust_product_stock(
  p_product_id uuid,
  p_new_stock integer,
  p_reason text
)
returns public.stock_movements
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor_id uuid := auth.uid();
  v_product public.products%rowtype;
  v_movement public.stock_movements%rowtype;
  v_cost bigint;
  v_remaining integer;
  v_take integer;
  v_batch record;
  v_reason text := btrim(coalesce(p_reason, ''));
begin
  if v_actor_id is null then
    raise exception 'Authentication required';
  end if;
  if not exists (
    select 1 from public.staff_roles sr
     where sr.user_id = v_actor_id and sr.role in ('admin', 'employee')
  ) then
    raise exception 'Only authorized staff can adjust stock';
  end if;
  if p_new_stock is null or p_new_stock < 0 then
    raise exception 'Stock must be a whole number greater than or equal to zero';
  end if;
  if char_length(v_reason) < 5 or char_length(v_reason) > 240 then
    raise exception 'Enter an adjustment reason between 5 and 240 characters';
  end if;

  select * into v_product
    from public.products
   where id = p_product_id
   for update;
  if not found then raise exception 'Product not found'; end if;
  if p_new_stock = v_product.stock then
    raise exception 'New stock must be different from current stock';
  end if;

  if p_new_stock < v_product.stock then
    v_remaining := v_product.stock - p_new_stock;
    for v_batch in
      select ri.id, ri.quantity_remaining
        from public.purchase_receipt_items ri
       where ri.product_id = p_product_id
         and ri.quantity_remaining > 0
       order by ri.created_at asc, ri.id asc
       for update
    loop
      exit when v_remaining = 0;
      v_take := least(v_remaining, v_batch.quantity_remaining);
      update public.purchase_receipt_items
         set quantity_remaining = quantity_remaining - v_take
       where id = v_batch.id;
      v_remaining := v_remaining - v_take;
    end loop;
  else
    v_remaining := p_new_stock - v_product.stock;
    select pc.unit_cost_paise into v_cost
      from public.product_costs pc
     where pc.product_id = p_product_id;
    if v_cost is not null then
      insert into public.purchase_receipt_items(
        receipt_id, product_id, product_name, quantity_received, quantity_remaining,
        unit_cost_paise, line_subtotal_paise, allocated_extra_cost_paise,
        landed_unit_cost_paise, line_landed_cost_paise, batch_source, source_reference
      ) values (
        null, v_product.id, v_product.name, v_remaining, v_remaining,
        v_cost, v_remaining::bigint * v_cost, 0, v_cost,
        v_remaining::bigint * v_cost, 'stock_adjustment', v_reason
      );
    end if;
  end if;

  perform set_config('timora.stock_movement_handled', 'true', true);
  update public.products
     set stock = p_new_stock, updated_at = now()
   where id = p_product_id;

  insert into public.stock_movements (
    product_id, product_name, actor_id, actor_email,
    previous_stock, new_stock, change_quantity, reason
  ) values (
    v_product.id, v_product.name, v_actor_id, auth.jwt() ->> 'email',
    v_product.stock, p_new_stock, p_new_stock - v_product.stock, v_reason
  ) returning * into v_movement;

  perform set_config('timora.stock_movement_handled', 'false', true);
  return v_movement;
end;
$$;

revoke all on function private.adjust_product_stock(uuid,integer,text) from public, anon;
grant execute on function private.adjust_product_stock(uuid,integer,text) to authenticated;

-- 20261203225000_add_permission_gated_finance_cost_summary
create or replace function public.get_finance_order_cost_summary(p_order_ids uuid[])
returns table(
  order_id uuid,
  total_units bigint,
  costed_units bigint,
  uncosted_units bigint,
  cost_of_goods_paise bigint
)
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null
     or not public.timora_has_staff_permission('view_profit_analytics') then
    raise exception 'permission denied';
  end if;
  if p_order_ids is null or cardinality(p_order_ids) > 500 then
    raise exception 'provide no more than 500 order IDs per request';
  end if;

  return query
  select o.id,
         coalesce(sum(oi.quantity), 0)::bigint,
         coalesce(sum(coalesce(s.costed_quantity, 0)), 0)::bigint,
         coalesce(sum(greatest(0, oi.quantity - coalesce(s.costed_quantity, 0))), 0)::bigint,
         coalesce(sum(coalesce(s.unit_cost_paise, 0)::numeric * coalesce(s.costed_quantity, 0)), 0)::bigint
    from public.orders o
    join public.order_items oi on oi.order_id = o.id
    left join public.order_item_cost_snapshots s on s.order_item_id = oi.id
   where o.id = any(p_order_ids)
     and o.payment_status = 'paid'
     and o.order_status <> 'cancelled'
   group by o.id;
end;
$$;

revoke all on function public.get_finance_order_cost_summary(uuid[]) from public, anon;
grant execute on function public.get_finance_order_cost_summary(uuid[]) to authenticated;

alter function public.admin_set_product_cost(uuid,bigint,text,text,text) set schema private;
revoke all on function private.admin_set_product_cost(uuid,bigint,text,text,text) from public,anon,authenticated;
grant execute on function private.admin_set_product_cost(uuid,bigint,text,text,text) to authenticated;
create function public.admin_set_product_cost(p_product_id uuid,p_unit_cost_paise bigint,p_supplier_name text,p_supplier_sku text,p_note text) returns jsonb language sql security invoker set search_path='' as $$select private.admin_set_product_cost(p_product_id,p_unit_cost_paise,p_supplier_name,p_supplier_sku,p_note)$$;
revoke all on function public.admin_set_product_cost(uuid,bigint,text,text,text) from public,anon;
grant execute on function public.admin_set_product_cost(uuid,bigint,text,text,text) to authenticated;

alter function public.admin_receive_purchase_receipt(text,text,date,bigint,bigint,text,jsonb) set schema private;
revoke all on function private.admin_receive_purchase_receipt(text,text,date,bigint,bigint,text,jsonb) from public,anon,authenticated;
grant execute on function private.admin_receive_purchase_receipt(text,text,date,bigint,bigint,text,jsonb) to authenticated;
create function public.admin_receive_purchase_receipt(p_supplier_name text,p_invoice_number text,p_received_on date,p_freight_paise bigint,p_other_costs_paise bigint,p_notes text,p_items jsonb) returns uuid language sql security invoker set search_path='' as $$select private.admin_receive_purchase_receipt(p_supplier_name,p_invoice_number,p_received_on,p_freight_paise,p_other_costs_paise,p_notes,p_items)$$;
revoke all on function public.admin_receive_purchase_receipt(text,text,date,bigint,bigint,text,jsonb) from public,anon;
grant execute on function public.admin_receive_purchase_receipt(text,text,date,bigint,bigint,text,jsonb) to authenticated;

alter function public.get_finance_order_cost_summary(uuid[]) set schema private;
revoke all on function private.get_finance_order_cost_summary(uuid[]) from public,anon,authenticated;
grant execute on function private.get_finance_order_cost_summary(uuid[]) to authenticated;
create function public.get_finance_order_cost_summary(p_order_ids uuid[]) returns table(order_id uuid,total_units bigint,costed_units bigint,uncosted_units bigint,cost_of_goods_paise bigint) language sql security invoker set search_path='' as $$select * from private.get_finance_order_cost_summary(p_order_ids)$$;
revoke all on function public.get_finance_order_cost_summary(uuid[]) from public,anon;
grant execute on function public.get_finance_order_cost_summary(uuid[]) to authenticated;

revoke all on public.stock_movements,public.product_costs,public.product_cost_history,public.order_item_cost_snapshots,public.purchase_receipts,public.purchase_receipt_items,public.inventory_batch_allocations from public,anon;
commit;