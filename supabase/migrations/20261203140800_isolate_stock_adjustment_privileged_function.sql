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
