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
  if jsonb_typeof(p_items) <> 'array'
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
