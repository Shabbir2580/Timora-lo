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
  if p_order_id is null or p_reason not in ('damaged','wrong_item','missing_item','not_as_described','other') then
    raise exception 'Invalid order or return reason';
  end if;
  if char_length(coalesce(p_customer_note,'')) > 1500 then raise exception 'Return note is too long'; end if;
  if jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) < 1 or jsonb_array_length(p_items) > 50 then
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
       where pc.product_id::text=v_order_item.product_id;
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
  if p_disposition not in ('restock','damaged','quarantine','not_received')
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
