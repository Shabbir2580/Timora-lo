-- Clean-install foundation reconstructed from Timora's application contracts.
-- Only for a NEW empty database. NOT a complete production schema.
-- No seed users, live products, orders or payments. No checkout RPC is enabled.
begin;
create schema if not exists timora_private;
revoke all on schema timora_private from public, anon, authenticated;

create table public.staff_roles (
  user_id uuid primary key references auth.users(id) on delete cascade,
  role text not null check (role in ('admin','employee')),
  created_at timestamptz not null default now()
);
alter table public.staff_roles enable row level security;
revoke all on public.staff_roles from public, anon, authenticated;
grant select on public.staff_roles to authenticated;
create function timora_private.is_admin() returns boolean
language sql stable security definer set search_path = ''
as $$ select (select auth.uid()) is not null and exists(select 1 from public.staff_roles where user_id=(select auth.uid()) and role='admin') $$;
revoke all on function timora_private.is_admin() from public,anon,authenticated;
grant usage on schema timora_private to authenticated;
grant execute on function timora_private.is_admin() to authenticated;
create policy staff_read on public.staff_roles for select to authenticated
using (user_id=(select auth.uid()) or (select timora_private.is_admin()));

create table public.products (
  id uuid primary key default gen_random_uuid(),
  name text not null check (char_length(btrim(name)) between 1 and 160),
  slug text not null unique check (slug ~ '^[a-z0-9]+(-[a-z0-9]+)*$'),
  description text not null default '',
  category text not null check (char_length(btrim(category)) between 1 and 100),
  price numeric(12,2) not null check (price >= 0),
  compare_at_price numeric(12,2) check(compare_at_price >= 0),
  image_url text not null default '',
  images text[] not null default '{}',
  videos text[] not null default '{}',
  tags text[] not null default '{}',
  stock integer not null default 0 check(stock >= 0),
  is_active boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
alter table public.products enable row level security;
revoke all on public.products from public,anon,authenticated;
grant select on public.products to anon,authenticated;
-- Intentionally no client product writes until audited stock and catalogue RPCs are installed.
create policy public_active_products on public.products for select to anon,authenticated using(is_active);
create policy staff_read_products on public.products for select to authenticated
using(exists(select 1 from public.staff_roles where user_id=(select auth.uid()) and role in ('admin','employee')));
create index products_active_created_idx on public.products(created_at desc) where is_active;
create index products_active_category_idx on public.products(category) where is_active;

create table public.addresses (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  full_name text not null check(char_length(btrim(full_name)) between 1 and 120),
  phone text not null check(phone ~ '^[0-9]{10}$'),
  address text not null check(char_length(btrim(address)) between 1 and 500),
  landmark text,
  city text not null check(char_length(btrim(city)) between 1 and 100),
  state text not null check(char_length(btrim(state)) between 1 and 100),
  pincode text not null check(pincode ~ '^[0-9]{6}$'),
  delivery_note text,
  address_label text not null default 'Home',
  is_default boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
alter table public.addresses enable row level security;
revoke all on public.addresses from public,anon,authenticated;
grant select,insert,update,delete on public.addresses to authenticated;
create policy address_read on public.addresses for select to authenticated using(user_id=(select auth.uid()));
create policy address_insert on public.addresses for insert to authenticated with check(user_id=(select auth.uid()));
create policy address_update on public.addresses for update to authenticated using(user_id=(select auth.uid())) with check(user_id=(select auth.uid()));
create policy address_delete on public.addresses for delete to authenticated using(user_id=(select auth.uid()));
create index addresses_owner_created_idx on public.addresses(user_id,created_at desc);
create unique index addresses_single_default_idx on public.addresses(user_id) where is_default;

create table public.orders (
  id uuid primary key default gen_random_uuid(),
  customer_id uuid not null references auth.users(id) on delete restrict,
  customer_name text not null,
  customer_email text not null,
  customer_phone text not null,
  address text not null, landmark text, city text not null, state text not null,
  pincode text not null check(pincode ~ '^[0-9]{6}$'), delivery_note text,
  subtotal_paise bigint not null default 0 check(subtotal_paise>=0),
  shipping_paise bigint not null default 0 check(shipping_paise>=0),
  discount_paise bigint not null default 0 check(discount_paise>=0),
  coupon_code text, total_paise bigint not null default 0 check(total_paise>=0),
  order_status text not null default 'pending_payment' check(order_status in ('pending_payment','confirmed','processing','shipped','delivered','cancelled')),
  payment_status text not null default 'pending' check(payment_status in ('pending','paid','failed','refunded')),
  payment_provider text check(payment_provider in ('upi_qr','whatsapp','cod','razorpay')),
  payment_reference text,
  cod_approved_by uuid references auth.users(id) on delete set null,
  cod_approved_at timestamptz, cod_rejection_reason text, cod_collected_at timestamptz,
  payment_verified_at timestamptz, tracking_number text, courier_name text,
  shipped_at timestamptz, delivered_at timestamptz,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now()
);
alter table public.orders enable row level security;
revoke all on public.orders from public,anon,authenticated;
grant select on public.orders to authenticated;
create policy customer_order_read on public.orders for select to authenticated using(customer_id=(select auth.uid()));
create policy staff_order_read on public.orders for select to authenticated
using(exists(select 1 from public.staff_roles where user_id=(select auth.uid()) and role in ('admin','employee')));
create index orders_customer_created_idx on public.orders(customer_id,created_at desc);
create index orders_status_created_idx on public.orders(order_status,created_at);

create table public.order_items (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references public.orders(id) on delete cascade,
  product_id uuid references public.products(id) on delete set null,
  product_name text not null, product_slug text not null, variant text not null default 'Default',
  quantity integer not null check(quantity between 1 and 99),
  unit_price_paise bigint not null check(unit_price_paise>=0),
  line_total_paise bigint not null check(line_total_paise>=0),
  created_at timestamptz not null default now()
);
alter table public.order_items enable row level security;
revoke all on public.order_items from public,anon,authenticated;
grant select on public.order_items to authenticated;
create policy visible_order_items on public.order_items for select to authenticated
using(exists(select 1 from public.orders o where o.id=order_id));
create index order_items_order_idx on public.order_items(order_id);
create index order_items_product_idx on public.order_items(product_id);

commit;
