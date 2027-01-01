begin;
create table public.product_reviews(
 id uuid primary key default gen_random_uuid(),
 product_id uuid not null references public.products(id) on delete restrict,
 customer_id uuid not null references auth.users(id) on delete restrict,
 rating integer not null check(rating between 1 and 5),
 title text not null check(char_length(btrim(title)) between 1 and 120),
 body text not null check(char_length(btrim(body)) between 1 and 2000),
 status text not null default 'pending' check(status in ('pending','approved','rejected')),
 created_at timestamptz not null default now(),updated_at timestamptz not null default now(),
 unique(customer_id,product_id)
);
alter table public.product_reviews enable row level security;
revoke all on public.product_reviews from public,anon,authenticated;
grant select on public.product_reviews to authenticated;
grant select(id,product_id,rating,title,body,status,created_at) on public.product_reviews to anon;
create policy reviews_public on public.product_reviews for select to anon,authenticated using(status='approved');
create policy reviews_own_staff on public.product_reviews for select to authenticated using(customer_id=(select auth.uid()) or exists(select 1 from public.staff_roles where user_id=(select auth.uid()) and role in ('admin','employee')));
create index reviews_product_status_idx on public.product_reviews(product_id,status,created_at desc);
create function private.submit_product_review(p_product_id uuid,p_rating integer,p_title text,p_body text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid(); rid uuid;
begin
 if u is null then raise exception 'Authentication required'; end if;
 if not exists(select 1 from public.orders o join public.order_items i on i.order_id=o.id where o.customer_id=u and o.order_status='delivered' and o.payment_status='paid' and i.product_id=p_product_id) then raise exception 'Only verified purchasers can submit a review'; end if;
 if p_rating is null or p_rating not between 1 and 5 or char_length(btrim(coalesce(p_title,''))) not between 1 and 120 or char_length(btrim(coalesce(p_body,''))) not between 1 and 2000 then raise exception 'Invalid review details'; end if;
 insert into public.product_reviews(product_id,customer_id,rating,title,body) values(p_product_id,u,p_rating,btrim(p_title),btrim(p_body)) returning id into rid;
 return jsonb_build_object('success',true,'review_id',rid);
end;$$;
revoke all on function private.submit_product_review(uuid,integer,text,text) from public,anon;
grant execute on function private.submit_product_review(uuid,integer,text,text) to authenticated;
create function public.submit_product_review(p_product_id uuid,p_rating integer,p_title text,p_body text) returns jsonb language sql security invoker set search_path='' as $$select private.submit_product_review(p_product_id,p_rating,p_title,p_body)$$;
revoke all on function public.submit_product_review(uuid,integer,text,text) from public,anon;
grant execute on function public.submit_product_review(uuid,integer,text,text) to authenticated;

alter table public.product_reviews
  add column if not exists image_urls text[] not null default '{}';

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('product-review-photos', 'product-review-photos', true, 5242880, array['image/jpeg','image/png','image/webp'])
on conflict (id) do update
set public = excluded.public,
    file_size_limit = excluded.file_size_limit,
    allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "Public can view product review photos" on storage.objects;
create policy "Public can view product review photos"
on storage.objects for select to anon, authenticated
using (bucket_id = 'product-review-photos');

drop policy if exists "Customers upload own product review photos" on storage.objects;
create policy "Customers upload own product review photos"
on storage.objects for insert to authenticated
with check (
  bucket_id = 'product-review-photos'
  and (storage.foldername(name))[1] = auth.uid()::text
  and lower(storage.extension(name)) in ('jpg','jpeg','png','webp')
);

create or replace function public.attach_product_review_photos(p_product_id uuid, p_image_urls text[])
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_user_id uuid := auth.uid();
  v_path text;
begin
  if v_user_id is null then raise exception 'authentication required'; end if;
  if p_image_urls is null or cardinality(p_image_urls) > 4 then raise exception 'A review can include up to four photos.'; end if;
  foreach v_path in array coalesce(p_image_urls, array[]::text[]) loop
    if length(v_path) > 500 or v_path !~ ('^' || v_user_id::text || '/[^/]+[.](jpg|jpeg|png|webp)$') then
      raise exception 'Invalid review photo path.';
    end if;
  end loop;
  update public.product_reviews
     set image_urls = coalesce(p_image_urls, array[]::text[]), updated_at = now()
   where product_id = p_product_id
     and customer_id = v_user_id
     and status = 'pending';
  if not found then raise exception 'Submit your review before attaching photos.'; end if;
  return jsonb_build_object('success', true, 'photo_count', cardinality(coalesce(p_image_urls, array[]::text[])));
end
$function$;

revoke all on function public.attach_product_review_photos(uuid,text[]) from public, anon;
grant execute on function public.attach_product_review_photos(uuid,text[]) to authenticated;

-- Bind review photo attachments to real objects uploaded by the authenticated
-- customer. A valid-looking path alone is not proof of ownership or upload.
create or replace function public.attach_product_review_photos(
  p_product_id uuid,
  p_image_urls text[]
)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_user_id uuid := auth.uid();
  v_path text;
  v_review_id uuid;
  v_photo_count integer := cardinality(coalesce(p_image_urls, array[]::text[]));
  v_distinct_count integer;
  v_metadata jsonb;
begin
  if v_user_id is null then
    raise exception 'authentication required';
  end if;

  if p_product_id is null or p_image_urls is null
     or v_photo_count < 1 or v_photo_count > 4 then
    raise exception 'A review must include between one and four photos.';
  end if;

  select count(distinct path)
    into v_distinct_count
    from unnest(p_image_urls) as paths(path);

  if v_distinct_count <> v_photo_count then
    raise exception 'Duplicate review photo paths are not allowed.';
  end if;

  select r.id
    into v_review_id
    from public.product_reviews r
   where r.product_id = p_product_id
     and r.customer_id = v_user_id
     and r.status = 'pending'
   order by r.created_at desc, r.id desc
   limit 1
   for update;

  if v_review_id is null then
    raise exception 'Submit your review before attaching photos.';
  end if;

  foreach v_path in array p_image_urls loop
    if length(v_path) > 500
       or v_path !~ ('^' || v_user_id::text || '/[^/]+[.](jpg|jpeg|png|webp)$') then
      raise exception 'Invalid review photo path.';
    end if;

    select o.metadata
      into v_metadata
      from storage.objects o
     where o.bucket_id = 'product-review-photos'
       and o.name = v_path
       and o.owner_id = v_user_id::text;

    if not found then
      raise exception 'A review photo is missing or was not uploaded by your account.';
    end if;

    if coalesce(v_metadata->>'mimetype', '') not in ('image/jpeg','image/png','image/webp')
       or coalesce((v_metadata->>'size')::bigint, 0) < 1
       or (v_metadata->>'size')::bigint > 5242880 then
      raise exception 'Review photos must be JPG, PNG or WebP and no larger than 5 MB.';
    end if;

    if exists (
      select 1
        from public.product_reviews other_review
       where other_review.id <> v_review_id
         and other_review.image_urls @> array[v_path]::text[]
    ) then
      raise exception 'A photo is already attached to another review.';
    end if;
  end loop;

  update public.product_reviews
     set image_urls = p_image_urls,
         updated_at = now()
   where id = v_review_id;

  return jsonb_build_object(
    'success', true,
    'review_id', v_review_id,
    'photo_count', v_photo_count
  );
end
$function$;

revoke all on function public.attach_product_review_photos(uuid, text[]) from public, anon;
grant execute on function public.attach_product_review_photos(uuid, text[]) to authenticated;

-- Permit customers to remove only their own review-photo uploads when no
-- review currently references the object. Deletion still goes through Storage API.
drop policy if exists "Customers delete unattached own product review photos" on storage.objects;

create policy "Customers delete unattached own product review photos"
on storage.objects
for delete
to authenticated
using (
  bucket_id = 'product-review-photos'
  and owner_id = (select auth.uid())::text
  and (storage.foldername(name))[1] = (select auth.uid())::text
  and not exists (
    select 1
    from public.product_reviews r
    where r.image_urls @> array[storage.objects.name]::text[]
  )
);

create or replace function public.moderate_product_review(p_review_id uuid, p_decision text)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_review public.product_reviews%rowtype;
begin
  if auth.uid() is null or not exists (
    select 1 from public.staff_roles
    where user_id = auth.uid() and role in ('admin','employee')
  ) then
    raise exception 'permission denied';
  end if;

  if p_decision is null or p_decision not in ('approved','rejected') then
    raise exception 'invalid moderation decision';
  end if;

  select * into v_review
  from public.product_reviews
  where id = p_review_id
  for update;

  if not found then
    raise exception 'review not found';
  end if;

  if v_review.status = p_decision then
    return jsonb_build_object(
      'success', true,
      'review_id', p_review_id,
      'status', p_decision,
      'unchanged', true
    );
  end if;

  update public.product_reviews
  set status = p_decision, updated_at = now()
  where id = p_review_id;

  insert into public.staff_audit_log(actor_id, action, entity_type, entity_id, details)
  values (
    auth.uid(),
    'product_review_moderated',
    'product_reviews',
    p_review_id::text,
    jsonb_build_object(
      'product_id', v_review.product_id,
      'customer_id', v_review.customer_id,
      'previous_status', v_review.status,
      'new_status', p_decision,
      'rating', v_review.rating
    )
  );

  return jsonb_build_object('success', true, 'review_id', p_review_id, 'status', p_decision);
end;
$function$;


revoke all on function public.moderate_product_review(uuid,text) from public, anon;
grant execute on function public.moderate_product_review(uuid,text) to authenticated, service_role;

-- Timora loyalty and referral foundation.
-- Earn 1 point per ₹100 on paid, delivered orders. On a referred customer's first
-- paid, delivered order, both the referrer and the new customer receive 100 bonus points.
-- Points are recorded only; checkout redemption is intentionally not enabled by this migration.

create table if not exists public.customer_referrals (
  customer_id uuid primary key references auth.users(id) on delete cascade,
  referral_code text not null unique,
  referred_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  constraint customer_referrals_code_format check (referral_code ~ '^[A-F0-9]{10}$'),
  constraint customer_referrals_no_self_referral check (referred_by is null or referred_by <> customer_id)
);

create table if not exists public.loyalty_points_ledger (
  id uuid primary key default gen_random_uuid(),
  customer_id uuid not null references auth.users(id) on delete cascade,
  order_id uuid not null references public.orders(id) on delete restrict,
  points integer not null check (points > 0),
  entry_type text not null check (entry_type in ('order_earned', 'referral_bonus_referrer', 'referral_bonus_friend')),
  created_at timestamptz not null default now(),
  constraint loyalty_points_order_entry_unique unique (customer_id, order_id, entry_type)
);

create index if not exists customer_referrals_referred_by_idx on public.customer_referrals(referred_by);
create index if not exists loyalty_points_customer_created_idx on public.loyalty_points_ledger(customer_id, created_at desc);

alter table public.customer_referrals enable row level security;
alter table public.loyalty_points_ledger enable row level security;

drop policy if exists "Customers can view their own referral code" on public.customer_referrals;
create policy "Customers can view their own referral code"
on public.customer_referrals for select to authenticated
using (customer_id = auth.uid());

drop policy if exists "Customers can view their own loyalty points" on public.loyalty_points_ledger;
create policy "Customers can view their own loyalty points"
on public.loyalty_points_ledger for select to authenticated
using (customer_id = auth.uid());

revoke all on public.customer_referrals from anon, authenticated;
grant select on public.customer_referrals to authenticated;
revoke all on public.loyalty_points_ledger from anon, authenticated;
grant select on public.loyalty_points_ledger to authenticated;

create or replace function public.create_customer_referral_profile()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_code text;
  v_referrer uuid;
  v_input_code text;
begin
  v_input_code := upper(trim(coalesce(new.raw_user_meta_data ->> 'referral_code', '')));

  if v_input_code <> '' then
    select cr.customer_id into v_referrer
      from public.customer_referrals cr
     where cr.referral_code = v_input_code
       and cr.customer_id <> new.id
     limit 1;
  end if;

  loop
    v_code := substr(upper(md5(new.id::text || clock_timestamp()::text || random()::text)), 1, 10);
    exit when not exists (
      select 1 from public.customer_referrals cr where cr.referral_code = v_code
    );
  end loop;

  insert into public.customer_referrals(customer_id, referral_code, referred_by)
  values (new.id, v_code, v_referrer)
  on conflict (customer_id) do nothing;

  return new;
end
$function$;

drop trigger if exists on_auth_user_created_customer_referral on auth.users;
create trigger on_auth_user_created_customer_referral
after insert on auth.users
for each row execute function public.create_customer_referral_profile();

-- Existing customers also need their own referral code when this migration is first applied.
do $backfill$
declare
  v_user record;
  v_code text;
begin
  for v_user in
    select u.id
      from auth.users u
     where not exists (
       select 1 from public.customer_referrals cr where cr.customer_id = u.id
     )
  loop
    loop
      v_code := substr(upper(md5(v_user.id::text || clock_timestamp()::text || random()::text)), 1, 10);
      exit when not exists (
        select 1 from public.customer_referrals cr where cr.referral_code = v_code
      );
    end loop;

    insert into public.customer_referrals(customer_id, referral_code)
    values (v_user.id, v_code)
    on conflict do nothing;
  end loop;
end
$backfill$;

create or replace function public.award_timora_loyalty_points()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_customer_id uuid;
  v_order_id uuid;
  v_total_paise bigint;
  v_points integer;
  v_referrer uuid;
  v_has_referral_bonus boolean;
begin
  if new.customer_id is null
     or new.order_status <> 'delivered'
     or new.payment_status <> 'paid'
     or coalesce(new.total_paise, 0) <= 0 then
    return new;
  end if;

  v_customer_id := new.customer_id;
  v_order_id := new.id;
  v_total_paise := new.total_paise;
  v_points := floor(v_total_paise::numeric / 10000)::integer;

  if v_points > 0 then
    insert into public.loyalty_points_ledger(customer_id, order_id, points, entry_type)
    values (v_customer_id, v_order_id, v_points, 'order_earned')
    on conflict (customer_id, order_id, entry_type) do nothing;
  end if;

  -- Referral bonuses are awarded only once per referred customer and only
  -- after their first successfully paid and delivered order.
  select cr.referred_by into v_referrer
    from public.customer_referrals cr
   where cr.customer_id = v_customer_id
   for update;

  if v_referrer is not null then
    select exists (
      select 1 from public.loyalty_points_ledger l
       where l.customer_id = v_customer_id
         and l.entry_type = 'referral_bonus_friend'
    ) into v_has_referral_bonus;

    if not v_has_referral_bonus then
      insert into public.loyalty_points_ledger(customer_id, order_id, points, entry_type)
      values
        (v_customer_id, v_order_id, 100, 'referral_bonus_friend'),
        (v_referrer, v_order_id, 100, 'referral_bonus_referrer')
      on conflict (customer_id, order_id, entry_type) do nothing;
    end if;
  end if;

  return new;
end
$function$;

drop trigger if exists on_order_insert_award_timora_points on public.orders;
create trigger on_order_insert_award_timora_points
after insert on public.orders
for each row execute function public.award_timora_loyalty_points();

drop trigger if exists on_order_delivered_award_timora_points on public.orders;
create trigger on_order_delivered_award_timora_points
after update of order_status, payment_status, total_paise
on public.orders
for each row execute function public.award_timora_loyalty_points();

create or replace function public.apply_my_referral_code(p_referral_code text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_user_id uuid := auth.uid();
  v_code text := upper(trim(coalesce(p_referral_code, '')));
  v_referrer uuid;
  v_existing_referrer uuid;
begin
  if v_user_id is null then
    raise exception 'authentication required';
  end if;

  if v_code !~ '^[A-F0-9]{10}$' then
    raise exception 'Enter a valid 10-character referral code.';
  end if;

  select cr.customer_id into v_referrer
    from public.customer_referrals cr
   where cr.referral_code = v_code
   limit 1;

  if v_referrer is null or v_referrer = v_user_id then
    raise exception 'That referral code is invalid.';
  end if;

  select cr.referred_by into v_existing_referrer
    from public.customer_referrals cr
   where cr.customer_id = v_user_id
   for update;

  if not found then
    raise exception 'Your referral profile is not ready yet.';
  end if;

  if v_existing_referrer is not null then
    if v_existing_referrer = v_referrer then
      return jsonb_build_object('success', true, 'already_applied', true);
    end if;
    raise exception 'A referral code has already been applied to this account.';
  end if;

  if exists (
    select 1 from public.orders o where o.customer_id = v_user_id
  ) then
    raise exception 'Referral codes must be applied before placing an order.';
  end if;

  update public.customer_referrals
     set referred_by = v_referrer
   where customer_id = v_user_id
     and referred_by is null;

  if not found then
    raise exception 'A referral code could not be applied to this account.';
  end if;

  return jsonb_build_object('success', true, 'already_applied', false);
end
$function$;

create or replace function public.get_my_rewards_summary()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_user_id uuid := auth.uid();
  v_code text;
  v_balance bigint;
  v_referral_count bigint;
  v_entries jsonb;
begin
  if v_user_id is null then
    raise exception 'authentication required';
  end if;

  select cr.referral_code into v_code
    from public.customer_referrals cr
   where cr.customer_id = v_user_id;

  select coalesce(sum(l.points), 0) into v_balance
    from public.loyalty_points_ledger l
   where l.customer_id = v_user_id;

  select count(*) into v_referral_count
    from public.customer_referrals cr
   where cr.referred_by = v_user_id;

  select coalesce(jsonb_agg(jsonb_build_object(
    'id', recent.id,
    'order_id', recent.order_id,
    'points', recent.points,
    'entry_type', recent.entry_type,
    'created_at', recent.created_at
  ) order by recent.created_at desc), '[]'::jsonb)
  into v_entries
  from (
    select l.id, l.order_id, l.points, l.entry_type, l.created_at
      from public.loyalty_points_ledger l
     where l.customer_id = v_user_id
     order by l.created_at desc
     limit 20
  ) recent;

  return jsonb_build_object(
    'referral_code', v_code,
    'points_balance', v_balance,
    'referral_count', v_referral_count,
    'entries', v_entries,
    'earning_rule', '1 point per ₹100 on paid, delivered orders',
    'referral_rule', '100 bonus points for each person after their first paid, delivered order, for both people'
  );
end
$function$;

revoke all on function public.create_customer_referral_profile() from public, anon, authenticated;
revoke all on function public.award_timora_loyalty_points() from public, anon, authenticated;
revoke all on function public.get_my_rewards_summary() from public, anon;
revoke all on function public.apply_my_referral_code(text) from public, anon;
grant execute on function public.apply_my_referral_code(text) to authenticated;
grant execute on function public.get_my_rewards_summary() to authenticated;

grant select(image_urls) on public.product_reviews to anon;
revoke all on public.customer_referrals,public.loyalty_points_ledger from public,anon;
alter function public.attach_product_review_photos(uuid,text[]) set schema private;
revoke all on function private.attach_product_review_photos(uuid,text[]) from public,anon,authenticated;
grant execute on function private.attach_product_review_photos(uuid,text[]) to authenticated;
create function public.attach_product_review_photos(p_product_id uuid,p_image_urls text[]) returns jsonb language sql security invoker set search_path='' as $$select private.attach_product_review_photos(p_product_id,p_image_urls)$$;
revoke all on function public.attach_product_review_photos(uuid,text[]) from public,anon;
grant execute on function public.attach_product_review_photos(uuid,text[]) to authenticated;
alter function public.moderate_product_review(uuid,text) set schema private;
revoke all on function private.moderate_product_review(uuid,text) from public,anon,authenticated;
grant execute on function private.moderate_product_review(uuid,text) to authenticated;
create function public.moderate_product_review(p_review_id uuid,p_decision text) returns jsonb language sql security invoker set search_path='' as $$select private.moderate_product_review(p_review_id,p_decision)$$;
revoke all on function public.moderate_product_review(uuid,text) from public,anon;
grant execute on function public.moderate_product_review(uuid,text) to authenticated;
alter function public.apply_my_referral_code(text) set schema private;
revoke all on function private.apply_my_referral_code(text) from public,anon,authenticated;
grant execute on function private.apply_my_referral_code(text) to authenticated;
create function public.apply_my_referral_code(p_referral_code text) returns jsonb language sql security invoker set search_path='' as $$select private.apply_my_referral_code(p_referral_code)$$;
revoke all on function public.apply_my_referral_code(text) from public,anon;
grant execute on function public.apply_my_referral_code(text) to authenticated;
alter function public.get_my_rewards_summary() set schema private;
revoke all on function private.get_my_rewards_summary() from public,anon,authenticated;
grant execute on function private.get_my_rewards_summary() to authenticated;
create function public.get_my_rewards_summary() returns jsonb language sql security invoker set search_path='' as $$select private.get_my_rewards_summary()$$;
revoke all on function public.get_my_rewards_summary() from public,anon;
grant execute on function public.get_my_rewards_summary() to authenticated;
commit;