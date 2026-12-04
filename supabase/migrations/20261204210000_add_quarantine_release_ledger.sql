create table if not exists public.return_quarantine_releases (
  id uuid primary key default gen_random_uuid(),
  return_request_item_id uuid not null references public.return_request_items(id) on delete restrict,
  quantity integer not null check (quantity > 0),
  unit_cost_paise bigint not null check (unit_cost_paise > 0),
  note text not null default '',
  released_by uuid not null references auth.users(id) on delete restrict,
  released_at timestamptz not null default now(),
  check (char_length(note) <= 1000)
);
create index if not exists return_quarantine_releases_date_idx
  on public.return_quarantine_releases(released_at desc);
create index if not exists return_quarantine_releases_item_idx
  on public.return_quarantine_releases(return_request_item_id);

alter table public.return_quarantine_releases enable row level security;
revoke all on public.return_quarantine_releases from anon,authenticated;
grant select on public.return_quarantine_releases to authenticated;
create policy "Authorized finance staff can read quarantine releases"
on public.return_quarantine_releases for select to authenticated
using (
  exists(select 1 from public.staff_roles sr where sr.user_id=(select auth.uid()) and sr.role='admin')
  or public.timora_has_staff_permission('view_profit_analytics')
);

create or replace function public.admin_release_quarantined_return_item(
  p_return_item_id uuid,
  p_release_quantity integer,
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
  v_remaining integer;
  v_release_id uuid;
begin
  if v_actor is null or not exists(select 1 from public.staff_roles sr where sr.user_id=v_actor and sr.role='admin') then
    raise exception 'Only an administrator can release quarantined stock';
  end if;
  if p_release_quantity is null or p_release_quantity < 1 or char_length(coalesce(p_note,'')) > 1000 then
    raise exception 'Enter a valid release quantity and note';
  end if;
  select * into v_item from public.return_request_items where id=p_return_item_id for update;
  if not found then raise exception 'Return item not found'; end if;
  if v_item.disposition <> 'quarantine' or v_item.inspected_quantity is null then
    raise exception 'Only inspected quarantined items can be released';
  end if;
  v_remaining := v_item.inspected_quantity - v_item.quarantine_released_quantity;
  if p_release_quantity > v_remaining then raise exception 'Release quantity exceeds the quarantined quantity remaining'; end if;
  select * into v_request from public.return_requests where id=v_item.return_request_id;
  select * into v_product from public.products where id=v_item.product_id for update;
  if not found then raise exception 'Product no longer exists'; end if;
  v_cost := v_item.unit_cost_paise;
  if v_cost is null or v_cost <= 0 then
    select pc.unit_cost_paise into v_cost from public.product_costs pc where pc.product_id=v_item.product_id;
  end if;
  if v_cost is null or v_cost <= 0 then raise exception 'Cannot release stock until a valid product cost is recorded'; end if;

  v_previous := v_product.stock;
  insert into public.purchase_receipt_items(
    receipt_id,product_id,product_name,quantity_received,quantity_remaining,
    unit_cost_paise,line_subtotal_paise,allocated_extra_cost_paise,
    landed_unit_cost_paise,line_landed_cost_paise,batch_source,source_reference
  ) values (
    null,v_product.id,v_product.name,p_release_quantity,p_release_quantity,
    v_cost,p_release_quantity::bigint*v_cost,0,v_cost,
    p_release_quantity::bigint*v_cost,'customer_return',
    'Quarantine release from return request '||v_request.id::text
  );

  perform set_config('timora.stock_movement_handled','true',true);
  update public.products set stock=stock+p_release_quantity,updated_at=now() where id=v_product.id;
  insert into public.stock_movements(
    product_id,product_name,actor_id,actor_email,previous_stock,new_stock,change_quantity,reason
  ) values (
    v_product.id,v_product.name,v_actor,v_email,v_previous,v_previous+p_release_quantity,
    p_release_quantity,'Quarantine release from customer return: '||v_request.id::text
  );
  perform set_config('timora.stock_movement_handled','false',true);

  update public.return_request_items
     set quarantine_released_quantity=quarantine_released_quantity+p_release_quantity,
         quarantine_released_at=now(),
         quarantine_released_by=v_actor,
         unit_cost_paise=coalesce(unit_cost_paise,v_cost)
   where id=p_return_item_id;

  insert into public.return_quarantine_releases(return_request_item_id,quantity,unit_cost_paise,note,released_by)
  values(p_return_item_id,p_release_quantity,v_cost,btrim(coalesce(p_note,'')),v_actor)
  returning id into v_release_id;

  insert into public.staff_audit_log(actor_id,action,entity_type,entity_id,details)
  values(v_actor,'return_quarantine_released','return_request_items',p_return_item_id::text,
    jsonb_build_object('return_request_id',v_request.id,'release_id',v_release_id,
      'released_quantity',p_release_quantity,
      'total_released_quantity',v_item.quarantine_released_quantity+p_release_quantity,
      'remaining_quarantined_quantity',v_remaining-p_release_quantity,'note',btrim(coalesce(p_note,''))));

  return jsonb_build_object('success',true,'return_item_id',p_return_item_id,
    'release_id',v_release_id,'released_quantity',p_release_quantity,
    'remaining_quarantined_quantity',v_remaining-p_release_quantity);
end;
$$;
revoke all on function public.admin_release_quarantined_return_item(uuid,integer,text) from public,anon;
grant execute on function public.admin_release_quarantined_return_item(uuid,integer,text) to authenticated;