begin;
-- The initial notification migration already handles all order events and deduplication.
drop trigger if exists notify_order_change on public.orders;
drop function if exists private.notify_order_change();

-- Expose only a boolean; customers cannot change the operational checkout switch.
create function timora_public_api.checkout_available() returns boolean
language sql stable security definer set search_path=''
as $$ select coalesce((select enabled from private.checkout_control where id=1),false) $$;
revoke all on function timora_public_api.checkout_available() from public,anon,authenticated;
grant execute on function timora_public_api.checkout_available() to anon,authenticated;
create function public.get_checkout_availability() returns boolean
language sql stable security invoker set search_path=''
as $$ select timora_public_api.checkout_available() $$;
revoke all on function public.get_checkout_availability() from public,anon,authenticated;
grant execute on function public.get_checkout_availability() to anon,authenticated;

-- Opt-in account cart recovery. Never store payment details, addresses or stale prices.
create table public.saved_customer_carts(
 user_id uuid primary key references auth.users(id) on delete cascade,
 items jsonb not null check(jsonb_typeof(items)='array' and jsonb_array_length(items) between 1 and 50),
 updated_at timestamptz not null default now(),
 expires_at timestamptz not null default (now()+interval '30 days')
);
alter table public.saved_customer_carts enable row level security;
revoke all on public.saved_customer_carts from public,anon,authenticated;
grant select,delete on public.saved_customer_carts to authenticated;
create policy customer_saved_cart_read on public.saved_customer_carts for select to authenticated
using(user_id=(select auth.uid()) and expires_at>now());
create policy customer_saved_cart_delete on public.saved_customer_carts for delete to authenticated
using(user_id=(select auth.uid()));
create index saved_customer_carts_expiry_idx on public.saved_customer_carts(expires_at);
create function private.save_customer_cart(p_items jsonb) returns integer
language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid(); n integer; normalized jsonb;
begin
 if u is null then raise exception 'Authentication required'; end if;
 if p_items is null or jsonb_typeof(p_items)<>'array' then raise exception 'Invalid saved cart'; end if;
 if jsonb_array_length(p_items) not between 1 and 50 then raise exception 'Save 1 to 50 products'; end if;
 if exists(select 1 from jsonb_array_elements(p_items) v where jsonb_typeof(v)<>'object' or coalesce(v->>'productId','') !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' or coalesce(v->>'quantity','') !~ '^[1-9][0-9]?$') then raise exception 'Invalid product or quantity'; end if;
 select count(distinct (v->>'productId')::uuid),jsonb_agg(jsonb_build_object('productId',(v->>'productId')::uuid,'quantity',(v->>'quantity')::integer) order by (v->>'productId')::uuid) into n,normalized from jsonb_array_elements(p_items) v;
 if n<>jsonb_array_length(p_items) then raise exception 'Duplicate products'; end if;
 if exists(select 1 from jsonb_array_elements(normalized) v left join public.products p on p.id=(v->>'productId')::uuid and p.is_active where p.id is null) then raise exception 'Remove unavailable products before saving'; end if;
 insert into public.saved_customer_carts(user_id,items) values(u,normalized)
 on conflict(user_id) do update set items=excluded.items,updated_at=now(),expires_at=now()+interval '30 days';
 return n;
end;$$;
revoke all on function private.save_customer_cart(jsonb) from public,anon,authenticated;
grant execute on function private.save_customer_cart(jsonb) to authenticated;
create function public.save_customer_cart(p_items jsonb) returns integer language sql security invoker set search_path='' as $$select private.save_customer_cart(p_items)$$;
revoke all on function public.save_customer_cart(jsonb) from public,anon,authenticated;
grant execute on function public.save_customer_cart(jsonb) to authenticated;
commit;