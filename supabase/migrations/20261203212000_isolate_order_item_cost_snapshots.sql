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
