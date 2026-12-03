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
    elsif v_item.product_id ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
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

revoke all on function private.adjust_product_stock(uuid,integer,text) from public, anon;\ngrant execute on function private.adjust_product_stock(uuid,integer,text) to authenticated;
