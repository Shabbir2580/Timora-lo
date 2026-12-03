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
