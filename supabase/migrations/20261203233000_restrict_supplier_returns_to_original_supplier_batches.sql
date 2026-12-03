create or replace function public.admin_post_inventory_adjustment(
  p_adjustment_type text,p_supplier_name text,p_credit_reference text,p_credit_amount_paise bigint,p_reason text,p_items jsonb
)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid:=auth.uid(); v_type text:=lower(btrim(coalesce(p_adjustment_type,'')));
  v_supplier text:=nullif(btrim(p_supplier_name),''); v_reference text:=nullif(btrim(p_credit_reference),'');
  v_reason text:=btrim(coalesce(p_reason,'')); v_id uuid; v_item jsonb;
  v_batch_id uuid; v_product_id uuid; v_qty integer; v_batch public.purchase_receipt_items%rowtype;
  v_product public.products%rowtype; v_receipt_supplier text; v_previous integer;
  v_total bigint:=0; v_email text:=auth.jwt()->>'email';
begin
  if v_actor is null or not exists(select 1 from public.staff_roles sr where sr.user_id=v_actor and sr.role='admin') then raise exception 'Only an administrator can post inventory adjustments'; end if;
  if v_type not in ('supplier_return','damaged_writeoff') then raise exception 'Invalid inventory adjustment type'; end if;
  if char_length(v_reason) not between 5 and 500 then raise exception 'Enter a reason between 5 and 500 characters'; end if;
  if v_type='supplier_return' then
    if v_supplier is null or char_length(v_supplier) not between 2 and 120 then raise exception 'Supplier name is required'; end if;
    if char_length(coalesce(p_credit_reference,''))>120 then raise exception 'Credit reference is too long'; end if;
    if p_credit_amount_paise is not null and p_credit_amount_paise<0 then raise exception 'Credit amount cannot be negative'; end if;
  elsif v_supplier is not null or v_reference is not null or p_credit_amount_paise is not null then
    raise exception 'Supplier credit details are only valid for supplier returns';
  end if;
  if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items)<1 or jsonb_array_length(p_items)>100 then raise exception 'Select between 1 and 100 inventory batches'; end if;
  if (select count(*) from jsonb_array_elements(p_items))
     <> (select count(distinct (value->>'batchId')::uuid) from jsonb_array_elements(p_items)) then
    raise exception 'Each batch can appear only once';
  end if;
  for v_item in select value from jsonb_array_elements(p_items) order by (value->>'productId')::uuid loop
    if coalesce(v_item->>'quantity','') !~ '^[0-9]+$' then raise exception 'Quantity must be a whole number'; end if;
    v_qty:=(v_item->>'quantity')::integer; v_batch_id:=(v_item->>'batchId')::uuid; v_product_id:=(v_item->>'productId')::uuid;
    if v_qty<1 or v_qty>100000 then raise exception 'Quantity is outside the supported range'; end if;
    select * into v_product from public.products where id=v_product_id for update;
    if not found then raise exception 'Product no longer exists'; end if;
    select * into v_batch from public.purchase_receipt_items where id=v_batch_id and product_id=v_product_id for update;
    if not found then raise exception 'Selected inventory batch does not belong to this product'; end if;
    if v_batch.quantity_remaining<v_qty then raise exception 'Requested quantity exceeds the batch quantity still available'; end if;
    if v_product.stock<v_qty then raise exception 'Requested quantity exceeds current product stock'; end if;
    if v_type='supplier_return' then
      if v_batch.batch_source<>'supplier_receipt' or v_batch.receipt_id is null then raise exception 'Supplier returns must reference an original supplier receipt batch'; end if;
      select pr.supplier_name into v_receipt_supplier from public.purchase_receipts pr where pr.id=v_batch.receipt_id;
      if lower(coalesce(v_receipt_supplier,''))<>lower(v_supplier) then raise exception 'Supplier name does not match the selected receipt batch'; end if;
    end if;
    v_total:=v_total+v_qty::bigint*v_batch.landed_unit_cost_paise;
    if v_total>100000000000000 then raise exception 'Adjustment value exceeds the supported range'; end if;
  end loop;
  insert into public.inventory_adjustments(adjustment_type,supplier_name,credit_reference,credit_amount_paise,reason,total_cost_paise,posted_by)
  values(v_type,case when v_type='supplier_return' then v_supplier end,case when v_type='supplier_return' then v_reference end,case when v_type='supplier_return' then p_credit_amount_paise end,v_reason,v_total,v_actor)
  returning id into v_id;
  for v_item in select value from jsonb_array_elements(p_items) order by (value->>'productId')::uuid loop
    v_qty:=(v_item->>'quantity')::integer; v_batch_id:=(v_item->>'batchId')::uuid; v_product_id:=(v_item->>'productId')::uuid;
    select * into v_product from public.products where id=v_product_id for update;
    select * into v_batch from public.purchase_receipt_items where id=v_batch_id and product_id=v_product_id for update;
    v_previous:=v_product.stock;
    update public.purchase_receipt_items set quantity_remaining=quantity_remaining-v_qty where id=v_batch_id;
    perform set_config('timora.stock_movement_handled','true',true);
    update public.products set stock=stock-v_qty,updated_at=now() where id=v_product_id;
    insert into public.stock_movements(product_id,product_name,actor_id,actor_email,previous_stock,new_stock,change_quantity,reason)
    values(v_product_id,v_product.name,v_actor,v_email,v_previous,v_previous-v_qty,-v_qty,case when v_type='supplier_return' then 'Supplier return: ' else 'Damaged/expired write-off: ' end||v_reason);
    perform set_config('timora.stock_movement_handled','false',true);
    insert into public.inventory_adjustment_items(adjustment_id,receipt_item_id,product_id,product_name,quantity,unit_cost_paise,line_cost_paise)
    values(v_id,v_batch_id,v_product_id,v_product.name,v_qty,v_batch.landed_unit_cost_paise,v_qty::bigint*v_batch.landed_unit_cost_paise);
  end loop;
  return v_id;
end;
$$;
revoke all on function public.admin_post_inventory_adjustment(text,text,text,bigint,text,jsonb) from public,anon,authenticated;
grant execute on function public.admin_post_inventory_adjustment(text,text,text,bigint,text,jsonb) to authenticated;