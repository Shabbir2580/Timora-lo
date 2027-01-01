begin;
create policy staff_create_zero_stock_products on public.products for insert to authenticated
with check(stock=0 and exists(select 1 from public.staff_roles where user_id=(select auth.uid()) and role in ('admin','employee')));
create policy staff_edit_product_metadata on public.products for update to authenticated
using(exists(select 1 from public.staff_roles where user_id=(select auth.uid()) and role in ('admin','employee')))
with check(exists(select 1 from public.staff_roles where user_id=(select auth.uid()) and role in ('admin','employee')));
grant insert(name,slug,description,category,price,compare_at_price,image_url,images,videos,tags,stock,is_active,updated_at) on public.products to authenticated;
grant update(name,slug,description,category,price,compare_at_price,image_url,images,videos,tags,is_active,updated_at) on public.products to authenticated;
commit;