begin;
create table public.store_profile_settings (
 id smallint primary key default 1 check(id=1),
 business_name text not null default 'Timora' check(char_length(business_name) between 1 and 120),
 business_address text check(char_length(business_address)<=500),
 gstin text check(gstin ~ '^[0-9]{2}[A-Z]{5}[0-9]{4}[A-Z][1-9A-Z]Z[0-9A-Z]$'),
 support_email text check(char_length(support_email)<=254),
 support_phone text check(char_length(support_phone)<=30),
 return_policy text check(char_length(return_policy)<=2000),
 invoice_prefix text not null default 'TM' check(char_length(invoice_prefix) between 1 and 12),
 updated_by uuid references auth.users(id) on delete set null,
 updated_at timestamptz not null default now()
);
insert into public.store_profile_settings(id,business_name) values(1,'Timora');
alter table public.store_profile_settings enable row level security;
revoke all on public.store_profile_settings from public,anon,authenticated;
grant select on public.store_profile_settings to anon,authenticated;
grant insert,update on public.store_profile_settings to authenticated;
create policy public_store_profile on public.store_profile_settings for select to anon,authenticated using(id=1);
create policy admin_insert_store_profile on public.store_profile_settings for insert to authenticated with check(id=1 and exists(select 1 from public.staff_roles where user_id=(select auth.uid()) and role='admin'));
create policy admin_update_store_profile on public.store_profile_settings for update to authenticated using(id=1 and exists(select 1 from public.staff_roles where user_id=(select auth.uid()) and role='admin')) with check(id=1 and exists(select 1 from public.staff_roles where user_id=(select auth.uid()) and role='admin'));
commit;