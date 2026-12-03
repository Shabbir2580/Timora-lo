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
