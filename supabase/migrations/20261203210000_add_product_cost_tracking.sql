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
