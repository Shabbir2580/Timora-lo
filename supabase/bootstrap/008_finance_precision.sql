begin;
-- Revoking staff membership must also revoke its delegated permissions.
alter table public.staff_permissions add constraint staff_permissions_active_staff_fkey
foreign key(user_id) references public.staff_roles(user_id) on delete cascade;

-- Prefer exact FIFO allocations over rounded average unit snapshots.
create or replace function private.get_finance_order_cost_summary(p_order_ids uuid[])
returns table(order_id uuid,total_units bigint,costed_units bigint,uncosted_units bigint,cost_of_goods_paise bigint)
language plpgsql security definer set search_path=''
as $$
begin
 if auth.uid() is null or not public.timora_has_staff_permission('view_profit_analytics') then raise exception 'permission denied'; end if;
 if p_order_ids is null or cardinality(p_order_ids)>500 then raise exception 'provide no more than 500 order IDs per request'; end if;
 return query
 select o.id,sum(oi.quantity)::bigint,
 sum(coalesce(a.units,s.costed_quantity,0))::bigint,
 sum(greatest(0,oi.quantity-coalesce(a.units,s.costed_quantity,0)))::bigint,
 sum(coalesce(a.cost,s.unit_cost_paise::numeric*s.costed_quantity,0))::bigint
 from public.orders o
 join public.order_items oi on oi.order_id=o.id
 left join public.order_item_cost_snapshots s on s.order_item_id=oi.id
 left join lateral (
  select sum(ba.quantity)::bigint units,sum(ba.quantity::numeric*ba.unit_cost_paise) cost
  from public.inventory_batch_allocations ba where ba.order_item_id=oi.id and ba.restored_at is null
 ) a on true
 where o.id=any(p_order_ids) and o.payment_status='paid' and o.order_status<>'cancelled'
 group by o.id;
end;
$$;
revoke all on function private.get_finance_order_cost_summary(uuid[]) from public,anon;
grant execute on function private.get_finance_order_cost_summary(uuid[]) to authenticated;
commit;