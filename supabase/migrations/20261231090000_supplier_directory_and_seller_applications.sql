-- Apply in a test Supabase project first. No automatic seller privileges are granted.
begin;
create table if not exists public.supplier_contacts (
  id uuid primary key default gen_random_uuid(),
  business_name text not null check (char_length(btrim(business_name)) between 2 and 120),
  contact_name text not null default '' check (char_length(contact_name)<=120),
  email text not null default '' check (char_length(email)<=254),
  phone text not null default '' check (char_length(phone)<=40),
  notes text not null default '' check (char_length(notes)<=1000),
  active boolean not null default true,
  created_at timestamptz not null default now()
);
alter table public.supplier_contacts enable row level security;
revoke all on public.supplier_contacts from public, anon, authenticated;
grant select, insert, update on public.supplier_contacts to authenticated;
create policy supplier_contacts_admin_select on public.supplier_contacts for select to authenticated using (exists(select 1 from public.staff_roles where user_id=(select auth.uid()) and role='admin'));
create policy supplier_contacts_admin_insert on public.supplier_contacts for insert to authenticated with check (exists(select 1 from public.staff_roles where user_id=(select auth.uid()) and role='admin'));
create policy supplier_contacts_admin_update on public.supplier_contacts for update to authenticated using (exists(select 1 from public.staff_roles where user_id=(select auth.uid()) and role='admin')) with check (exists(select 1 from public.staff_roles where user_id=(select auth.uid()) and role='admin'));

create table if not exists public.seller_applications (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null unique references auth.users(id) on delete cascade,
  business_name text not null check (char_length(btrim(business_name)) between 2 and 120),
  contact_email text not null check (char_length(contact_email) between 3 and 254),
  contact_phone text not null check (char_length(contact_phone) between 7 and 40),
  category text not null check (char_length(btrim(category)) between 2 and 100),
  description text not null default '' check (char_length(description)<=1000),
  status text not null default 'pending' check (status in ('pending','approved','rejected')),
  created_at timestamptz not null default now(),
  reviewed_at timestamptz
);
alter table public.seller_applications enable row level security;
revoke all on public.seller_applications from public, anon, authenticated;
grant select on public.seller_applications to authenticated;
grant insert(user_id,business_name,contact_email,contact_phone,category,description) on public.seller_applications to authenticated;
grant update(status,reviewed_at) on public.seller_applications to authenticated;
create policy seller_application_read on public.seller_applications for select to authenticated using (user_id=(select auth.uid()) or exists(select 1 from public.staff_roles where user_id=(select auth.uid()) and role='admin'));
create policy seller_application_submit on public.seller_applications for insert to authenticated with check (user_id=(select auth.uid()) and status='pending' and reviewed_at is null);
create policy seller_application_review on public.seller_applications for update to authenticated using (status='pending' and exists(select 1 from public.staff_roles where user_id=(select auth.uid()) and role='admin')) with check (status in ('approved','rejected') and reviewed_at is not null and exists(select 1 from public.staff_roles where user_id=(select auth.uid()) and role='admin'));
create index if not exists seller_applications_status_created_idx on public.seller_applications(status,created_at desc);
commit;
