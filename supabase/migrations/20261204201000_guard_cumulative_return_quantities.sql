create or replace function private.guard_return_item_quantity()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_order_id uuid;
  v_order_item public.order_items%rowtype;
  v_prior_quantity integer;
begin
  select rr.order_id into v_order_id
    from public.return_requests rr
   where rr.id = new.return_request_id;
  if not found then raise exception 'Return request not found'; end if;

  select * into v_order_item
    from public.order_items oi
   where oi.id = new.order_item_id
   for update;
  if not found or v_order_item.order_id <> v_order_id
     or v_order_item.product_id::uuid <> new.product_id then
    raise exception 'Return item must belong to the request order and product';
  end if;

  select coalesce(sum(ri.claimed_quantity),0)::integer
    into v_prior_quantity
    from public.return_request_items ri
    join public.return_requests rr on rr.id = ri.return_request_id
   where ri.order_item_id = new.order_item_id
     and rr.status <> 'rejected';

  if v_prior_quantity + new.claimed_quantity > v_order_item.quantity then
    raise exception 'Cumulative return quantity cannot exceed the quantity purchased';
  end if;
  return new;
end;
$$;

revoke all on function private.guard_return_item_quantity() from public,anon,authenticated;
drop trigger if exists guard_return_item_quantity on public.return_request_items;
create trigger guard_return_item_quantity
before insert on public.return_request_items
for each row execute function private.guard_return_item_quantity();