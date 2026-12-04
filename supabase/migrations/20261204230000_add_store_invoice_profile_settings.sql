-- Admin-managed seller profile used by customer-facing invoices.
-- Public read access is intentional: invoices are generated in the customer's browser.
create table if not exists public.store_profile_settings (
  id smallint primary key default 1 check (id = 1),
  business_name text not null default 'Timora',
  business_address text,
  gstin text,
  support_email text,
  support_phone text,
  return_policy text,
  invoice_prefix text not null default 'TM',
  updated_by uuid references auth.users(id) on delete set null,
  updated_at timestamptz not null default now(),
  constraint store_profile_business_name_length check (char_length(business_name) between 1 and 120),
  constraint store_profile_address_length check (business_address is null or char_length(business_address) <= 500),
  constraint store_profile_gstin_format check (gstin is null or gstin ~ '^[0-9]{2}[A-Z]{5}[0-9]{4}[A-Z][1-9A-Z]Z[0-9A-Z]
  constraint store_profile_email_length check (support_email is null or char_length(support_email) <= 254),
  constraint store_profile_phone_length check (support_phone is null or char_length(support_phone) <= 30),
  constraint store_profile_policy_length check (return_policy is null or char_length(return_policy) <= 2000),
  constraint store_profile_prefix_length check (char_length(invoice_prefix) between 1 and 12)
);

insert into public.store_profile_settings (id, business_name)
values (1, 'Timora')
on conflict (id) do nothing;

alter table public.store_profile_settings enable row level security;

drop policy if exists "Store profile is readable for invoices" on public.store_profile_settings;
create policy "Store profile is readable for invoices"
on public.store_profile_settings for select
to anon, authenticated
using (id = 1);

drop policy if exists "Admins manage store profile" on public.store_profile_settings;
create policy "Admins manage store profile"
on public.store_profile_settings for all
to authenticated
using (
  id = 1 and exists (
    select 1 from public.staff_roles sr
    where sr.user_id = (select auth.uid()) and sr.role = 'admin'
  )
)
with check (
  id = 1 and exists (
    select 1 from public.staff_roles sr
    where sr.user_id = (select auth.uid()) and sr.role = 'admin'
  )
);

grant select on public.store_profile_settings to anon, authenticated;
grant insert, update on public.store_profile_settings to authenticated;
),
  constraint store_profile_email_length check (support_email is null or char_length(support_email) <= 254),
  constraint store_profile_phone_length check (support_phone is null or char_length(support_phone) <= 30),
  constraint store_profile_policy_length check (return_policy is null or char_length(return_policy) <= 2000),
  constraint store_profile_prefix_length check (char_length(invoice_prefix) between 1 and 12)
);

insert into public.store_profile_settings (id, business_name)
values (1, 'Timora')
on conflict (id) do nothing;

alter table public.store_profile_settings enable row level security;

drop policy if exists "Store profile is readable for invoices" on public.store_profile_settings;
create policy "Store profile is readable for invoices"
on public.store_profile_settings for select
to anon, authenticated
using (id = 1);

drop policy if exists "Admins manage store profile" on public.store_profile_settings;
create policy "Admins manage store profile"
on public.store_profile_settings for all
to authenticated
using (
  id = 1 and exists (
    select 1 from public.staff_roles sr
    where sr.user_id = (select auth.uid()) and sr.role = 'admin'
  )
)
with check (
  id = 1 and exists (
    select 1 from public.staff_roles sr
    where sr.user_id = (select auth.uid()) and sr.role = 'admin'
  )
);

grant select on public.store_profile_settings to anon, authenticated;
grant insert, update on public.store_profile_settings to authenticated;
