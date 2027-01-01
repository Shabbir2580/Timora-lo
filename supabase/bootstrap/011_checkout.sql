begin;
create table public.coupons (
 id uuid primary key default gen_random_uuid(),
 code text not null unique check(code ~ '^[A-Z0-9_-]{3,40}$'),
 discount_type text not null check(discount_type in ('percent','fixed')),
 discount_value numeric(14,2) not null check(discount_value>0),
 minimum_order_paise bigint not null default 0 check(minimum_order_paise>=0),
 max_discount_paise bigint check(max_discount_paise>0),
 usage_limit integer check(usage_limit>0), usage_count integer not null default 0 check(usage_count>=0),
 starts_at timestamptz, expires_at timestamptz, is_active boolean not null default false,
 created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
 check(discount_type<>'percent' or discount_value<100),
 check(discount_type<>'fixed' or discount_value=trunc(discount_value)),
 check(expires_at is null or starts_at is null or expires_at>starts_at)
);
alter table public.coupons enable row level security;
revoke all on public.coupons from public,anon,authenticated;
grant select,delete on public.coupons to authenticated;
grant insert(code,discount_type,discount_value,minimum_order_paise,max_discount_paise,usage_limit,starts_at,expires_at,is_active) on public.coupons to authenticated;
grant update(code,discount_type,discount_value,minimum_order_paise,max_discount_paise,usage_limit,starts_at,expires_at,is_active) on public.coupons to authenticated;
create policy admin_coupon_read on public.coupons for select to authenticated using((select timora_private.is_admin()));
create policy admin_coupon_insert on public.coupons for insert to authenticated with check((select timora_private.is_admin()) and usage_count=0);
create policy admin_coupon_update on public.coupons for update to authenticated using((select timora_private.is_admin())) with check((select timora_private.is_admin()));
create policy admin_coupon_delete on public.coupons for delete to authenticated using((select timora_private.is_admin()) and usage_count=0);
alter table public.orders add constraint orders_coupon_fk foreign key(coupon_code) references public.coupons(code) on update restrict on delete restrict;
create unique index orders_razorpay_reference_unique on public.orders(payment_reference) where payment_provider='razorpay' and payment_reference is not null;
create table private.checkout_control(id smallint primary key check(id=1),enabled boolean not null default false);
insert into private.checkout_control values(1,false);
alter table private.checkout_control enable row level security;
revoke all on private.checkout_control from public,anon,authenticated;
-- Repair the atomic checkout provider allowlist so server-created Razorpay orders can be initialized.
-- Uses the admin-managed coupons table; usage limits are serialized by locking the coupon row.
-- Shipping: ₹80 when subtotal is below ₹999; free at ₹999 and above.

drop function if exists public.create_order_atomic(text,text,text,text,text,text,text,text,text,text,jsonb,text);

create function public.create_order_atomic(
  p_customer_name text,
  p_customer_email text,
  p_customer_phone text,
  p_address text,
  p_landmark text,
  p_city text,
  p_state text,
  p_pincode text,
  p_delivery_note text,
  p_payment_provider text,
  p_items jsonb,
  p_coupon_code text default null
)
returns table (
  order_id uuid,
  subtotal_paise bigint,
  shipping_paise bigint,
  discount_paise bigint,
  total_paise bigint
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := auth.uid();
  v_order_id uuid;
  v_item jsonb;
  v_product_id uuid;
  v_variant text;
  v_quantity integer;
  v_price numeric;
  v_name text;
  v_slug text;
  v_stock integer;
  v_subtotal bigint := 0;
  v_shipping bigint := 0;
  v_discount bigint := 0;
  v_total bigint;
  v_coupon_code text := upper(nullif(btrim(p_coupon_code), ''));
  v_item_count integer;
  v_product_active boolean;
  v_coupon public.coupons%rowtype;
  v_coupon_found boolean := false;
begin
  if not exists(select 1 from private.checkout_control where id=1 and enabled) then raise exception 'Checkout is not yet enabled'; end if;
  if v_user_id is null then
    raise exception 'authentication required';
  end if;

  if nullif(btrim(p_customer_name), '') is null
    or nullif(btrim(p_customer_email), '') is null
    or nullif(btrim(p_customer_phone), '') is null
    or nullif(btrim(p_address), '') is null
    or nullif(btrim(p_city), '') is null
    or nullif(btrim(p_state), '') is null
    or coalesce(p_customer_phone,'') !~ '^[0-9]{10}$'
    or length(p_customer_name)>120 or length(p_customer_email)>254 or length(p_address)>500 or length(p_city)>100 or length(p_state)>100 or length(coalesce(p_landmark,''))>200 or length(coalesce(p_delivery_note,''))>500
    or coalesce(p_pincode, '') !~ '^\d{6}$'
  then
    raise exception 'invalid customer';
  end if;

  if p_payment_provider is null or p_payment_provider not in ('upi_qr', 'whatsapp', 'cod', 'razorpay') then
    raise exception 'invalid payment provider';
  end if;

  if p_items is null or jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) < 1 or jsonb_array_length(p_items) > 50 then
    raise exception 'invalid item list';
  end if;

  -- Lock product rows in deterministic UUID order before any stock changes.
  for v_item in
    select value from jsonb_array_elements(p_items)
    order by (value->>'productId')::uuid
  loop
    if coalesce(v_item->>'variant', 'Default') <> 'Default' then
      raise exception 'product options are not configured';
    end if;
    if coalesce(v_item->>'quantity', '') !~ '^\d+$' then
      raise exception 'invalid item quantity';
    end if;
    v_quantity := (v_item->>'quantity')::integer;
    if v_quantity < 1 or v_quantity > 99 then
      raise exception 'invalid item quantity';
    end if;
    v_product_id := (v_item->>'productId')::uuid;
    perform 1 from public.products p where p.id = v_product_id for update;
    if not found then raise exception 'product no longer available'; end if;
  end loop;

  select count(*) into v_item_count from jsonb_array_elements(p_items);
  if v_item_count < 1 then raise exception 'invalid item list'; end if;
  if v_item_count <> (
    select count(distinct (value->>'productId')::uuid)
    from jsonb_array_elements(p_items)
  ) then
    raise exception 'duplicate product lines are not allowed';
  end if;

  -- Validate and calculate from the locked live catalogue, never client prices.
  for v_item in select value from jsonb_array_elements(p_items)
  loop
    v_product_id := (v_item->>'productId')::uuid;
    v_quantity := (v_item->>'quantity')::integer;
    select p.name, p.slug, p.price, p.stock, p.is_active
      into v_name, v_slug, v_price, v_stock, v_product_active
      from public.products p where p.id = v_product_id;
    if not coalesce(v_product_active, false) then
      raise exception 'product no longer available';
    end if;
    if v_price is null or v_price < 0 or v_stock is null or v_stock < v_quantity then
      raise exception 'insufficient stock';
    end if;
    v_subtotal := v_subtotal + (round(v_price * 100)::bigint * v_quantity);
  end loop;

  if v_subtotal <= 0 then raise exception 'invalid order total'; end if;

  -- Shipping is INR 80 below INR 999 and free from INR 999 onward.
  -- Evaluate the threshold against the live subtotal before coupon discounts.
  v_shipping := case when v_subtotal >= 99900 then 0 else 8000 end;

  -- Lock the coupon row so simultaneous checkouts cannot exceed usage limits.
  if v_coupon_code is not null then
    select * into v_coupon from public.coupons c where c.code = v_coupon_code for update;
    if not found then raise exception 'Coupon code is invalid.'; end if;
    v_coupon_found := true;
    if not v_coupon.is_active then raise exception 'This coupon is inactive.'; end if;
    if v_coupon.starts_at is not null and v_coupon.starts_at > now() then raise exception 'This coupon is not active yet.'; end if;
    if v_coupon.expires_at is not null and v_coupon.expires_at <= now() then raise exception 'This coupon has expired.'; end if;
    if v_coupon.usage_limit is not null and v_coupon.usage_count >= v_coupon.usage_limit then raise exception 'This coupon has reached its usage limit.'; end if;
    if v_subtotal < v_coupon.minimum_order_paise then raise exception 'Your order does not meet this coupon minimum.'; end if;

    if v_coupon.discount_type = 'percent' then
      v_discount := floor(v_subtotal * v_coupon.discount_value / 100)::bigint;
      if v_coupon.max_discount_paise is not null then
        v_discount := least(v_discount, v_coupon.max_discount_paise);
      end if;
    elsif v_coupon.discount_type = 'fixed' then
      v_discount := least(v_subtotal, round(v_coupon.discount_value)::bigint);
    else
      raise exception 'This coupon has an unsupported discount type.';
    end if;
    v_discount := greatest(0, least(v_discount, v_subtotal));
  end if;

  v_total := v_subtotal + v_shipping - v_discount;
  if v_total <= 0 then raise exception 'invalid order total'; end if;

  insert into public.orders (
    customer_id, customer_name, customer_email, customer_phone,
    address, landmark, city, state, pincode, delivery_note,
    subtotal_paise, shipping_paise, discount_paise, coupon_code, total_paise,
    order_status, payment_status, payment_provider, payment_reference
  ) values (
    v_user_id, btrim(p_customer_name), lower(btrim(p_customer_email)), btrim(p_customer_phone),
    btrim(p_address), nullif(btrim(p_landmark), ''), btrim(p_city), btrim(p_state),
    btrim(p_pincode), nullif(btrim(p_delivery_note), ''),
    v_subtotal, v_shipping, v_discount, v_coupon_code, v_total,
    'pending_payment', 'pending', p_payment_provider, null
  ) returning id into v_order_id;

  if v_coupon_found then
    update public.coupons
    set usage_count = usage_count + 1, updated_at = now()
    where id = v_coupon.id;
  end if;

  for v_item in select value from jsonb_array_elements(p_items)
  loop
    v_product_id := (v_item->>'productId')::uuid;
    v_quantity := (v_item->>'quantity')::integer;
    v_variant := coalesce(nullif(btrim(v_item->>'variant'), ''), 'Default');
    select p.name, p.slug, p.price into v_name, v_slug, v_price
      from public.products p where p.id = v_product_id;
    insert into public.order_items (
      order_id, product_id, product_name, product_slug, quantity,
      unit_price_paise, line_total_paise, variant
    ) values (
      v_order_id, v_product_id, v_name, v_slug, v_quantity,
      round(v_price * 100)::bigint, round(v_price * 100)::bigint * v_quantity, v_variant
    );
    update public.products set stock = stock - v_quantity, updated_at = now()
      where id = v_product_id;
  end loop;

  return query select v_order_id, v_subtotal, v_shipping, v_discount, v_total;
end;
$$;

revoke all on function public.create_order_atomic(text,text,text,text,text,text,text,text,text,text,jsonb,text) from public, anon;
grant execute on function public.create_order_atomic(text,text,text,text,text,text,text,text,text,text,jsonb,text) to authenticated;

create or replace function public.preview_checkout_totals(
  p_items jsonb,
  p_coupon_code text default null
)
returns table (
  subtotal_paise bigint,
  shipping_paise bigint,
  discount_paise bigint,
  total_paise bigint,
  coupon_code text
)
language plpgsql
security definer
set search_path = ''
as $preview$
declare
  v_user_id uuid := auth.uid();
  v_item jsonb;
  v_product_id uuid;
  v_quantity integer;
  v_price numeric;
  v_stock integer;
  v_active boolean;
  v_subtotal bigint := 0;
  v_shipping bigint := 0;
  v_discount bigint := 0;
  v_total bigint;
  v_code text := upper(nullif(btrim(p_coupon_code), ''));
  v_coupon public.coupons%rowtype;
  v_item_count integer;
begin
  if v_user_id is null then raise exception 'authentication required'; end if;
  if p_items is null or jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) < 1 or jsonb_array_length(p_items) > 50 then
    raise exception 'invalid item list';
  end if;

  select count(*) into v_item_count from jsonb_array_elements(p_items);
  if v_item_count <> (select count(distinct (value->>'productId')::uuid) from jsonb_array_elements(p_items)) then
    raise exception 'duplicate product lines are not allowed';
  end if;

  for v_item in select value from jsonb_array_elements(p_items) loop
    if coalesce(v_item->>'variant', 'Default') <> 'Default' then raise exception 'product options are not configured'; end if;
    if coalesce(v_item->>'quantity', '') !~ '^[0-9]+$' then raise exception 'invalid item quantity'; end if;
    v_quantity := (v_item->>'quantity')::integer;
    if v_quantity < 1 or v_quantity > 99 then raise exception 'invalid item quantity'; end if;
    v_product_id := (v_item->>'productId')::uuid;
    select p.price, p.stock, p.is_active into v_price, v_stock, v_active
      from public.products p where p.id = v_product_id;
    if not found or not coalesce(v_active, false) then raise exception 'product no longer available'; end if;
    if v_price is null or v_price < 0 or v_stock is null or v_stock < v_quantity then raise exception 'insufficient stock'; end if;
    v_subtotal := v_subtotal + round(v_price * 100)::bigint * v_quantity;
  end loop;

  if v_subtotal <= 0 then raise exception 'invalid order total'; end if;
  v_shipping := case when v_subtotal >= 99900 then 0 else 8000 end;

  if v_code is not null then
    select * into v_coupon from public.coupons c where c.code = v_code;
    if not found then raise exception 'Coupon code is invalid.'; end if;
    if not v_coupon.is_active then raise exception 'This coupon is inactive.'; end if;
    if v_coupon.starts_at is not null and v_coupon.starts_at > now() then raise exception 'This coupon is not active yet.'; end if;
    if v_coupon.expires_at is not null and v_coupon.expires_at <= now() then raise exception 'This coupon has expired.'; end if;
    if v_coupon.usage_limit is not null and v_coupon.usage_count >= v_coupon.usage_limit then raise exception 'This coupon has reached its usage limit.'; end if;
    if v_subtotal < v_coupon.minimum_order_paise then raise exception 'Your order does not meet this coupon minimum.'; end if;
    if v_coupon.discount_type = 'percent' then
      v_discount := floor(v_subtotal * v_coupon.discount_value / 100)::bigint;
      if v_coupon.max_discount_paise is not null then v_discount := least(v_discount, v_coupon.max_discount_paise); end if;
    elsif v_coupon.discount_type = 'fixed' then
      v_discount := least(v_subtotal, round(v_coupon.discount_value)::bigint);
    else
      raise exception 'This coupon has an unsupported discount type.';
    end if;
    v_discount := greatest(0, least(v_discount, v_subtotal));
  end if;

  v_total := v_subtotal + v_shipping - v_discount;
  if v_total<=0 then raise exception 'invalid order total'; end if;
  return query select v_subtotal, v_shipping, v_discount, v_total, v_code;
end;
$preview$;

revoke all on function public.preview_checkout_totals(jsonb,text) from public, anon;
grant execute on function public.preview_checkout_totals(jsonb,text) to authenticated;


create or replace function public.cancel_my_pending_order(p_order_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $cancel$
declare
  v_order public.orders%rowtype;
  v_item record;
begin
  if auth.uid() is null then raise exception 'authentication required'; end if;
  select * into v_order from public.orders
    where id = p_order_id and customer_id = auth.uid()
    for update;
  if not found then raise exception 'order not found'; end if;
  if v_order.order_status <> 'pending_payment' or v_order.payment_status <> 'pending' then
    raise exception 'only unpaid pending orders can be cancelled';
  end if;
  if v_order.payment_provider = 'razorpay' then
    raise exception 'Razorpay orders must be cancelled through the verified payment service';
  end if;

  update public.orders set order_status = 'cancelled', updated_at = now() where id = p_order_id;
  for v_item in select product_id, quantity from public.order_items where order_id = p_order_id loop
    update public.products set stock = stock + v_item.quantity, updated_at = now()
      where id = v_item.product_id;
  end loop;
  if v_order.coupon_code is not null then
    update public.coupons set usage_count = greatest(0, usage_count - 1), updated_at = now()
      where code = v_order.coupon_code;
  end if;
  return jsonb_build_object('success', true, 'order_id', p_order_id);
end;
$cancel$;


-- COD requests need a staff approval window; do not expire them with the
-- short unpaid UPI/WhatsApp checkout timeout.
create or replace function public.expire_stale_pending_orders()
returns integer
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_order public.orders%rowtype;
  v_item record;
  v_count integer := 0;
begin
  if auth.uid() is not null and not exists (
    select 1 from public.staff_roles
    where user_id = auth.uid() and role in ('admin', 'employee')
  ) then
    raise exception 'permission denied';
  end if;

  for v_order in
    select *
    from public.orders
    where order_status = 'pending_payment'
      and payment_status = 'pending'
      and (
        (
          payment_provider = 'cod'
          and created_at < now() - interval '24 hours'
        )
        or (
          coalesce(payment_provider, '') not in ('razorpay', 'cod')
          and created_at < now() - interval '30 minutes'
        )
      )
    for update skip locked
  loop
    update public.orders
    set order_status = 'cancelled', updated_at = now()
    where id = v_order.id;

    for v_item in
      select product_id, quantity
      from public.order_items
      where order_id = v_order.id
    loop
      update public.products
      set stock = stock + v_item.quantity, updated_at = now()
      where id = v_item.product_id;
    end loop;

    if v_order.coupon_code is not null then
      update public.coupons
      set usage_count = greatest(0, usage_count - 1), updated_at = now()
      where code = v_order.coupon_code;
    end if;

    v_count := v_count + 1;
  end loop;

  return v_count;
end;
$function$;

revoke all on function public.expire_stale_pending_orders() from public, anon;
grant execute on function public.expire_stale_pending_orders() to authenticated, service_role;


create or replace function public.cancel_unpaid_razorpay_order(
  p_order_id uuid,
  p_razorpay_order_id text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $razcancel$
declare
  v_order public.orders%rowtype;
  v_item record;
begin
  if p_razorpay_order_id is not null and left(p_razorpay_order_id, 6) <> 'order_' then
    raise exception 'invalid Razorpay order ID';
  end if;
  select * into v_order from public.orders
    where id = p_order_id
      and payment_provider = 'razorpay'
      and ((p_razorpay_order_id is null and payment_reference is null) or payment_reference = p_razorpay_order_id)
      and order_status = 'pending_payment'
      and payment_status = 'pending'
    for update;
  if not found then raise exception 'pending Razorpay order not found'; end if;

  update public.orders set order_status = 'cancelled', updated_at = now() where id = p_order_id;
  for v_item in select product_id, quantity from public.order_items where order_id = p_order_id loop
    update public.products set stock = stock + v_item.quantity, updated_at = now()
      where id = v_item.product_id;
  end loop;
  if v_order.coupon_code is not null then
    update public.coupons set usage_count = greatest(0, usage_count - 1), updated_at = now()
      where code = v_order.coupon_code;
  end if;
  return jsonb_build_object('success', true, 'order_id', p_order_id);
end;
$razcancel$;

revoke all on function public.cancel_unpaid_razorpay_order(uuid,text) from public, anon, authenticated;
grant execute on function public.cancel_unpaid_razorpay_order(uuid,text) to service_role;


-- Payment finalization is a privileged server action. A signed-in customer must not be able
-- to call this RPC directly to mark an unpaid order as paid.
create or replace function public.verify_razorpay_order_payment(
  p_order_id uuid,
  p_razorpay_order_id text,
  p_payment_id text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $verify$
begin
  if p_razorpay_order_id is null or left(p_razorpay_order_id, 6) <> 'order_' or length(p_razorpay_order_id) < 10 then
    raise exception 'invalid Razorpay order ID';
  end if;
  if p_payment_id is null or left(p_payment_id, 4) <> 'pay_' or length(p_payment_id) < 8 then
    raise exception 'invalid Razorpay payment ID';
  end if;

  update public.orders
    set payment_status = 'paid',
        order_status = 'confirmed',
        payment_reference = left(p_payment_id, 200),
        payment_verified_at = now(),
        updated_at = now()
    where id = p_order_id
      and payment_provider = 'razorpay'
      and payment_status = 'pending'
      and order_status = 'pending_payment'
      and payment_reference = p_razorpay_order_id;

  if not found then raise exception 'Razorpay payment does not match a pending order'; end if;
  return jsonb_build_object('success', true, 'order_id', p_order_id, 'payment_status', 'paid');
end;
$verify$;

revoke all on function public.verify_razorpay_order_payment(uuid,text,text) from public, anon, authenticated;
grant execute on function public.verify_razorpay_order_payment(uuid,text,text) to service_role;

create or replace function public.review_cod_order(
  p_order_id uuid,
  p_decision text,
  p_rejection_reason text default null
)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_order public.orders%rowtype;
  v_item record;
  v_reason text := left(nullif(btrim(coalesce(p_rejection_reason, '')), ''), 500);
begin
  if auth.uid() is null or not exists (
    select 1 from public.staff_roles
    where user_id = auth.uid() and role in ('admin', 'employee')
  ) then
    raise exception 'permission denied';
  end if;

  if p_decision is null or p_decision not in ('approve', 'reject') then
    raise exception 'invalid decision';
  end if;

  if p_decision = 'reject' and v_reason is null then
    v_reason := 'Rejected by staff';
  end if;

  select * into v_order
  from public.orders
  where id = p_order_id
  for update;

  if not found
     or v_order.payment_provider <> 'cod'
     or v_order.order_status <> 'pending_payment'
     or v_order.payment_status <> 'pending' then
    raise exception 'order is not awaiting COD approval';
  end if;

  if p_decision = 'approve' then
    update public.orders
    set order_status = 'confirmed',
        cod_approved_by = auth.uid(),
        cod_approved_at = now(),
        updated_at = now()
    where id = p_order_id;
  else
    update public.orders
    set order_status = 'cancelled',
        cod_rejection_reason = v_reason,
        updated_at = now()
    where id = p_order_id;

    for v_item in
      select product_id, quantity from public.order_items where order_id = p_order_id
    loop
      update public.products
      set stock = stock + v_item.quantity, updated_at = now()
      where id = v_item.product_id;
    end loop;

    if v_order.coupon_code is not null then
      update public.coupons
      set usage_count = greatest(0, usage_count - 1), updated_at = now()
      where code = v_order.coupon_code;
    end if;
  end if;

  insert into public.staff_audit_log(actor_id, action, entity_type, entity_id, details)
  values (
    auth.uid(),
    case when p_decision = 'approve' then 'cod_order_approved' else 'cod_order_rejected' end,
    'orders',
    p_order_id::text,
    jsonb_build_object(
      'from_status', v_order.order_status,
      'to_status', case when p_decision = 'approve' then 'confirmed' else 'cancelled' end,
      'rejection_reason', case when p_decision = 'reject' then v_reason else null end,
      'total_paise', v_order.total_paise
    )
  );

  return jsonb_build_object('success', true, 'order_id', p_order_id, 'decision', p_decision);
end;
$function$;

create or replace function public.verify_order_payment(
  p_order_id uuid,
  p_payment_reference text default null
)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_order public.orders%rowtype;
  v_reference text := nullif(left(btrim(coalesce(p_payment_reference, '')), 200), '');
begin
  if auth.uid() is null or not exists (
    select 1 from public.staff_roles
    where user_id = auth.uid() and role in ('admin', 'employee')
  ) then
    raise exception 'permission denied';
  end if;

  select * into v_order
  from public.orders
  where id = p_order_id
  for update;

  if not found then
    raise exception 'order not found';
  end if;

  if v_order.payment_provider in ('cod', 'razorpay')
     or v_order.payment_status <> 'pending'
     or v_order.order_status <> 'pending_payment' then
    raise exception 'order is not awaiting manual payment verification';
  end if;

  if v_reference is null then raise exception 'Verified payment reference required'; end if;
  update public.orders
  set payment_status = 'paid',
      order_status = 'confirmed',
      payment_reference = v_reference,
      payment_verified_at = now(),
      updated_at = now()
  where id = p_order_id;

  insert into public.staff_audit_log(actor_id, action, entity_type, entity_id, details)
  values (
    auth.uid(),
    'manual_order_payment_verified',
    'orders',
    p_order_id::text,
    jsonb_build_object(
      'payment_provider', v_order.payment_provider,
      'payment_reference', v_reference,
      'total_paise', v_order.total_paise,
      'from_payment_status', v_order.payment_status,
      'to_payment_status', 'paid'
    )
  );

  return jsonb_build_object('success', true, 'order_id', p_order_id, 'payment_status', 'paid');
end;
$function$;


-- Block fulfilment when an order's item snapshots are missing or inconsistent.
-- This is enforced inside the SECURITY DEFINER RPC, not only in the admin UI.

create or replace function public.update_order_delivery(
  p_order_id uuid,
  p_new_status text,
  p_tracking_number text default null,
  p_courier_name text default null
)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_role text;
  v_order public.orders%rowtype;
  v_tracking text;
  v_courier text;
  v_item_count bigint;
  v_item_subtotal bigint;
  v_invalid_item_count bigint;
begin
  select sr.role into v_role
  from public.staff_roles sr
  where sr.user_id = auth.uid()
    and sr.role in ('admin', 'employee');

  if v_role is null then
    raise exception 'Admin or employee access required';
  end if;

  if p_new_status is null or p_new_status not in ('processing', 'shipped', 'delivered') then
    raise exception 'Invalid delivery status';
  end if;

  v_tracking := nullif(btrim(coalesce(p_tracking_number, '')), '');
  v_courier := nullif(btrim(coalesce(p_courier_name, '')), '');

  if v_tracking is not null and length(v_tracking) > 200 then
    raise exception 'Tracking number is too long';
  end if;
  if v_courier is not null and length(v_courier) > 120 then
    raise exception 'Courier name is too long';
  end if;

  select * into v_order
  from public.orders
  where id = p_order_id
  for update;

  if not found then
    raise exception 'Order not found';
  end if;

  if v_order.order_status = 'confirmed' and p_new_status <> 'processing' then
    raise exception 'Confirmed orders must move to processing first';
  elsif v_order.order_status = 'processing' and p_new_status <> 'shipped' then
    raise exception 'Processing orders must be shipped next';
  elsif v_order.order_status = 'shipped' and p_new_status <> 'delivered' then
    raise exception 'Shipped orders must be marked delivered next';
  elsif v_order.order_status in ('pending_payment', 'cancelled', 'delivered') then
    raise exception 'This order cannot be advanced through the delivery workflow';
  elsif v_order.order_status not in ('confirmed', 'processing', 'shipped') then
    raise exception 'This order cannot be updated';
  end if;

  -- Enforce payment eligibility at the database boundary as well as in the UI.
  if v_order.payment_provider = 'cod' then
    if v_order.cod_approved_at is null then
      raise exception 'COD order must be approved before fulfilment';
    end if;
  elsif v_order.payment_status <> 'paid' then
    raise exception 'Payment must be verified before fulfilment';
  end if;

  -- Validate the immutable purchase snapshot before any fulfilment transition.
  select
    count(*),
    coalesce(sum(oi.line_total_paise), 0),
    count(*) filter (
      where oi.quantity is null
         or oi.quantity < 1
         or oi.unit_price_paise is null
         or oi.unit_price_paise < 0
         or oi.line_total_paise is null
         or oi.line_total_paise <> oi.unit_price_paise * oi.quantity
    )
  into v_item_count, v_item_subtotal, v_invalid_item_count
  from public.order_items oi
  where oi.order_id = p_order_id;

  if v_item_count = 0 then
    raise exception 'Order has no item records; fulfilment is blocked until the order is reviewed';
  end if;

  if v_invalid_item_count > 0 then
    raise exception 'Order contains invalid item quantities or line totals; fulfilment is blocked';
  end if;

  if v_item_subtotal <> coalesce(v_order.subtotal_paise, 0) then
    raise exception 'Order item total does not match its recorded subtotal; fulfilment is blocked';
  end if;

  if p_new_status = 'shipped'
     and coalesce(v_tracking, nullif(btrim(coalesce(v_order.tracking_number, '')), '')) is null then
    raise exception 'Enter a tracking number before shipping';
  end if;
  if p_new_status = 'shipped'
     and coalesce(v_courier, nullif(btrim(coalesce(v_order.courier_name, '')), '')) is null then
    raise exception 'Enter a courier name before shipping';
  end if;

  update public.orders
  set order_status = p_new_status,
      tracking_number = coalesce(v_tracking, tracking_number),
      courier_name = coalesce(v_courier, courier_name),
      shipped_at = case when p_new_status = 'shipped' then coalesce(shipped_at, now()) else shipped_at end,
      delivered_at = case when p_new_status = 'delivered' then coalesce(delivered_at, now()) else delivered_at end,
      updated_at = now()
  where id = p_order_id;

  insert into public.staff_audit_log(actor_id, action, entity_type, entity_id, details)
  values (
    auth.uid(),
    'order_delivery_status_updated',
    'orders',
    p_order_id::text,
    jsonb_build_object(
      'from_status', v_order.order_status,
      'to_status', p_new_status,
      'tracking_number', coalesce(v_tracking, v_order.tracking_number),
      'courier_name', coalesce(v_courier, v_order.courier_name),
      'item_count', v_item_count,
      'item_subtotal_paise', v_item_subtotal
    )
  );

  return jsonb_build_object('success', true, 'order_id', p_order_id, 'order_status', p_new_status);
end;
$function$;

revoke all on function public.update_order_delivery(uuid,text,text,text) from public, anon;
grant execute on function public.update_order_delivery(uuid,text,text,text) to authenticated, service_role;

create or replace function public.mark_cod_collected(p_order_id uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_order public.orders%rowtype;
begin
  if auth.uid() is null or not exists (
    select 1 from public.staff_roles
    where user_id = auth.uid() and role in ('admin','employee')
  ) then
    raise exception 'permission denied';
  end if;

  select * into v_order
  from public.orders where id = p_order_id for update;

  if not found
     or v_order.payment_provider <> 'cod'
     or v_order.order_status <> 'delivered'
     or v_order.payment_status = 'paid'
     or v_order.cod_approved_at is null then
    raise exception 'COD can only be collected for an approved delivered order';
  end if;

  update public.orders
  set payment_status = 'paid',
      cod_collected_at = now(),
      payment_verified_at = now(),
      updated_at = now()
  where id = p_order_id;

  insert into public.staff_audit_log(actor_id, action, entity_type, entity_id, details)
  values (
    auth.uid(),
    'cod_payment_collected',
    'orders',
    p_order_id::text,
    jsonb_build_object(
      'payment_provider', 'cod',
      'payment_status_before', v_order.payment_status,
      'payment_status_after', 'paid',
      'order_status', v_order.order_status,
      'total_paise', v_order.total_paise
    )
  );

  return jsonb_build_object('success', true, 'order_id', p_order_id, 'payment_status', 'paid');
end;
$function$;


create function public.set_razorpay_order_reference(p_order_id uuid,p_razorpay_order_id text)
returns jsonb language plpgsql security invoker set search_path='' as $$
begin
 if p_razorpay_order_id is null or p_razorpay_order_id !~ '^order_[A-Za-z0-9]+$' then raise exception 'Invalid gateway order ID'; end if;
 update public.orders set payment_reference=p_razorpay_order_id,updated_at=now()
 where id=p_order_id and payment_provider='razorpay' and payment_status='pending' and order_status='pending_payment' and payment_reference is null;
 if not found then raise exception 'Pending gateway order not found'; end if;
 return jsonb_build_object('success',true,'order_id',p_order_id);
end;$$;
revoke all on function public.set_razorpay_order_reference(uuid,text) from public,anon,authenticated;
grant execute on function public.set_razorpay_order_reference(uuid,text) to service_role;
grant select,update on public.orders to service_role;
alter function public.create_order_atomic(text,text,text,text,text,text,text,text,text,text,jsonb,text) set schema private;
revoke all on function private.create_order_atomic(text,text,text,text,text,text,text,text,text,text,jsonb,text) from public,anon,authenticated,service_role;
grant execute on function private.create_order_atomic(text,text,text,text,text,text,text,text,text,text,jsonb,text) to authenticated,service_role;
create function public.create_order_atomic(p_customer_name text,p_customer_email text,p_customer_phone text,p_address text,p_landmark text,p_city text,p_state text,p_pincode text,p_delivery_note text,p_payment_provider text,p_items jsonb,p_coupon_code text default null) returns table(order_id uuid,subtotal_paise bigint,shipping_paise bigint,discount_paise bigint,total_paise bigint) language sql security invoker set search_path='' as $$select * from private.create_order_atomic(p_customer_name,p_customer_email,p_customer_phone,p_address,p_landmark,p_city,p_state,p_pincode,p_delivery_note,p_payment_provider,p_items,p_coupon_code)$$;
revoke all on function public.create_order_atomic(text,text,text,text,text,text,text,text,text,text,jsonb,text) from public,anon;
grant execute on function public.create_order_atomic(text,text,text,text,text,text,text,text,text,text,jsonb,text) to authenticated,service_role;
alter function public.preview_checkout_totals(jsonb,text) set schema private;
revoke all on function private.preview_checkout_totals(jsonb,text) from public,anon,authenticated,service_role;
grant execute on function private.preview_checkout_totals(jsonb,text) to authenticated,service_role;
create function public.preview_checkout_totals(p_items jsonb,p_coupon_code text default null) returns table(subtotal_paise bigint,shipping_paise bigint,discount_paise bigint,total_paise bigint,coupon_code text) language sql security invoker set search_path='' as $$select * from private.preview_checkout_totals(p_items,p_coupon_code)$$;
revoke all on function public.preview_checkout_totals(jsonb,text) from public,anon;
grant execute on function public.preview_checkout_totals(jsonb,text) to authenticated,service_role;
alter function public.cancel_my_pending_order(uuid) set schema private;
revoke all on function private.cancel_my_pending_order(uuid) from public,anon,authenticated,service_role;
grant execute on function private.cancel_my_pending_order(uuid) to authenticated,service_role;
create function public.cancel_my_pending_order(p_order_id uuid) returns jsonb language sql security invoker set search_path='' as $$select private.cancel_my_pending_order(p_order_id)$$;
revoke all on function public.cancel_my_pending_order(uuid) from public,anon;
grant execute on function public.cancel_my_pending_order(uuid) to authenticated,service_role;
alter function public.expire_stale_pending_orders() set schema private;
revoke all on function private.expire_stale_pending_orders() from public,anon,authenticated,service_role;
grant execute on function private.expire_stale_pending_orders() to authenticated,service_role;
create function public.expire_stale_pending_orders() returns integer language sql security invoker set search_path='' as $$select private.expire_stale_pending_orders()$$;
revoke all on function public.expire_stale_pending_orders() from public,anon;
grant execute on function public.expire_stale_pending_orders() to authenticated,service_role;
alter function public.review_cod_order(uuid,text,text) set schema private;
revoke all on function private.review_cod_order(uuid,text,text) from public,anon,authenticated,service_role;
grant execute on function private.review_cod_order(uuid,text,text) to authenticated,service_role;
create function public.review_cod_order(p_order_id uuid,p_decision text,p_rejection_reason text default null) returns jsonb language sql security invoker set search_path='' as $$select private.review_cod_order(p_order_id,p_decision,p_rejection_reason)$$;
revoke all on function public.review_cod_order(uuid,text,text) from public,anon;
grant execute on function public.review_cod_order(uuid,text,text) to authenticated,service_role;
alter function public.verify_order_payment(uuid,text) set schema private;
revoke all on function private.verify_order_payment(uuid,text) from public,anon,authenticated,service_role;
grant execute on function private.verify_order_payment(uuid,text) to authenticated,service_role;
create function public.verify_order_payment(p_order_id uuid,p_payment_reference text default null) returns jsonb language sql security invoker set search_path='' as $$select private.verify_order_payment(p_order_id,p_payment_reference)$$;
revoke all on function public.verify_order_payment(uuid,text) from public,anon;
grant execute on function public.verify_order_payment(uuid,text) to authenticated,service_role;
alter function public.update_order_delivery(uuid,text,text,text) set schema private;
revoke all on function private.update_order_delivery(uuid,text,text,text) from public,anon,authenticated,service_role;
grant execute on function private.update_order_delivery(uuid,text,text,text) to authenticated,service_role;
create function public.update_order_delivery(p_order_id uuid,p_new_status text,p_tracking_number text default null,p_courier_name text default null) returns jsonb language sql security invoker set search_path='' as $$select private.update_order_delivery(p_order_id,p_new_status,p_tracking_number,p_courier_name)$$;
revoke all on function public.update_order_delivery(uuid,text,text,text) from public,anon;
grant execute on function public.update_order_delivery(uuid,text,text,text) to authenticated,service_role;
alter function public.mark_cod_collected(uuid) set schema private;
revoke all on function private.mark_cod_collected(uuid) from public,anon,authenticated,service_role;
grant execute on function private.mark_cod_collected(uuid) to authenticated,service_role;
create function public.mark_cod_collected(p_order_id uuid) returns jsonb language sql security invoker set search_path='' as $$select private.mark_cod_collected(p_order_id)$$;
revoke all on function public.mark_cod_collected(uuid) from public,anon;
grant execute on function public.mark_cod_collected(uuid) to authenticated,service_role;
grant usage on schema private to service_role;
revoke all on function public.verify_razorpay_order_payment(uuid,text,text),public.cancel_unpaid_razorpay_order(uuid,text) from public,anon,authenticated;
grant execute on function public.verify_razorpay_order_payment(uuid,text,text),public.cancel_unpaid_razorpay_order(uuid,text) to service_role;
commit;