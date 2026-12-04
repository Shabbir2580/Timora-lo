revoke select on public.return_request_items from authenticated;
grant select (
  id,
  return_request_id,
  product_name,
  claimed_quantity,
  inspected_quantity,
  disposition,
  quarantine_released_quantity
) on public.return_request_items to authenticated;

create or replace function public.get_return_inventory_finance_events()
returns table (
  id uuid,
  event_type text,
  event_at timestamptz,
  quantity bigint,
  amount_paise bigint
)
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null or not (
    exists(select 1 from public.staff_roles sr where sr.user_id=auth.uid() and sr.role='admin')
    or public.timora_has_staff_permission('view_profit_analytics')
  ) then
    raise exception 'Finance permission required';
  end if;

  return query
  select ri.id,'restocked'::text,ri.inspected_at,ri.inspected_quantity::bigint,
         (ri.inspected_quantity::bigint*ri.unit_cost_paise)::bigint
    from public.return_request_items ri
   where ri.disposition='restock' and ri.inspected_at is not null and ri.unit_cost_paise is not null
  union all
  select ri.id,'damaged'::text,ri.inspected_at,ri.inspected_quantity::bigint,
         (ri.inspected_quantity::bigint*ri.unit_cost_paise)::bigint
    from public.return_request_items ri
   where ri.disposition='damaged' and ri.inspected_at is not null and ri.unit_cost_paise is not null
  union all
  select q.id,'quarantine_released'::text,q.released_at,q.quantity::bigint,
         (q.quantity::bigint*q.unit_cost_paise)::bigint
    from public.return_quarantine_releases q
  union all
  select null::uuid,'quarantine_held'::text,null::timestamptz,
         coalesce(sum(greatest(ri.inspected_quantity-ri.quarantine_released_quantity,0)),0)::bigint,
         coalesce(sum(greatest(ri.inspected_quantity-ri.quarantine_released_quantity,0)::bigint*ri.unit_cost_paise),0)::bigint
    from public.return_request_items ri
   where ri.disposition='quarantine';
end;
$$;

revoke all on function public.get_return_inventory_finance_events() from public,anon;
grant execute on function public.get_return_inventory_finance_events() to authenticated;