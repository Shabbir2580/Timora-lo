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
