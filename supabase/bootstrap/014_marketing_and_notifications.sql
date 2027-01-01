begin;
create table if not exists public.advertisers (
  id uuid primary key default gen_random_uuid(),
  advertiser_type text not null default 'external' check (advertiser_type in ('timora','external')),
  business_name text not null check (char_length(trim(business_name)) between 1 and 160),
  contact_name text,
  contact_email text,
  website_url text,
  status text not null default 'active' check (status in ('pending','active','paused','archived')),
  notes text,
  created_by uuid not null references auth.users(id) on delete restrict,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint advertisers_website_https check (website_url is null or website_url ~ '^https://')
);

create table if not exists public.ad_campaigns (
  id uuid primary key default gen_random_uuid(),
  advertiser_id uuid not null references public.advertisers(id) on delete restrict,
  campaign_name text not null check (char_length(trim(campaign_name)) between 1 and 160),
  campaign_type text not null check (campaign_type in ('timora_promotion','featured_product','external_ad')),
  placement text not null check (placement in ('homepage_hero','featured_product','category_banner','deals_banner','homepage_secondary')),
  headline text,
  description text,
  image_url text not null,
  destination_url text not null,
  product_id uuid references public.products(id) on delete set null,
  status text not null default 'draft' check (status in ('draft','pending_approval','approved','scheduled','live','paused','rejected','expired','archived')),
  starts_at timestamptz,
  ends_at timestamptz,
  budget_paise bigint check (budget_paise is null or budget_paise >= 0),
  cost_paise bigint check (cost_paise is null or cost_paise >= 0),
  rejection_reason text,
  created_by uuid not null references auth.users(id) on delete restrict,
  approved_by uuid references auth.users(id) on delete set null,
  published_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint ad_campaign_dates_valid check (ends_at is null or starts_at is null or ends_at > starts_at),
  constraint ad_campaign_destination_valid check (destination_url ~ '^https://' or destination_url ~ '^/[A-Za-z0-9/_?&=.%#-]*$'),
  constraint ad_campaign_image_https check (image_url ~ '^https://')
);

create index if not exists ad_campaigns_status_dates_idx on public.ad_campaigns(status, starts_at, ends_at);
create index if not exists ad_campaigns_advertiser_idx on public.ad_campaigns(advertiser_id, created_at desc);
create index if not exists ad_campaigns_product_idx on public.ad_campaigns(product_id) where product_id is not null;

create table if not exists public.ad_events (
  id bigint generated always as identity primary key,
  event_key uuid not null unique,
  campaign_id uuid not null references public.ad_campaigns(id) on delete restrict,
  event_type text not null check (event_type in ('impression','click','add_to_cart','purchase')),
  placement text not null check (placement in ('homepage_hero','featured_product','category_banner','deals_banner','homepage_secondary')),
  product_id uuid references public.products(id) on delete set null,
  order_id uuid references public.orders(id) on delete set null,
  click_id uuid,
  session_key text,
  value_paise bigint check (value_paise is null or value_paise >= 0),
  metadata jsonb not null default '{}'::jsonb check (jsonb_typeof(metadata) = 'object'),
  occurred_at timestamptz not null default now(),
  constraint ad_event_purchase_order check (event_type <> 'purchase' or order_id is not null)
);
create index if not exists ad_events_campaign_time_idx on public.ad_events(campaign_id, occurred_at desc);
create index if not exists ad_events_type_time_idx on public.ad_events(event_type, occurred_at desc);
create unique index if not exists ad_events_one_purchase_per_campaign_order_idx
  on public.ad_events(campaign_id, order_id) where event_type = 'purchase' and order_id is not null;

create table if not exists public.marketing_content (
  id uuid primary key default gen_random_uuid(),
  platform text not null default 'instagram' check (platform in ('instagram')),
  content_type text not null check (content_type in ('post','story','reel')),
  title text not null check (char_length(trim(title)) between 1 and 160),
  caption text,
  hashtags text[] not null default '{}',
  media_url text,
  destination_url text,
  status text not null default 'draft' check (status in ('draft','pending_approval','approved','scheduled','published','rejected','archived')),
  scheduled_at timestamptz,
  published_at timestamptz,
  external_post_id text,
  created_by uuid not null references auth.users(id) on delete restrict,
  approved_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint marketing_media_https check (media_url is null or media_url ~ '^https://'),
  constraint marketing_destination_valid check (destination_url is null or destination_url ~ '^https://' or destination_url ~ '^/[A-Za-z0-9/_?&=.%#-]*$')
);
create index if not exists marketing_content_status_schedule_idx on public.marketing_content(status, scheduled_at);


alter table public.advertisers enable row level security;
alter table public.ad_campaigns enable row level security;
alter table public.ad_events enable row level security;
alter table public.marketing_content enable row level security;
revoke all on public.advertisers,public.ad_campaigns,public.ad_events,public.marketing_content from public,anon,authenticated;
grant select on public.advertisers,public.ad_campaigns,public.ad_events,public.marketing_content to authenticated;
grant insert,update,delete on public.advertisers,public.marketing_content to authenticated;
grant insert,update on public.ad_campaigns to authenticated;
create or replace function public.timora_guard_campaign_publishing()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
  if auth.uid() is null then
    raise exception 'authentication required';
  end if;

  if tg_op = 'INSERT' then
    if new.created_by <> auth.uid() then
      raise exception 'created_by must match the signed-in user';
    end if;

    if new.status not in ('draft', 'pending_approval')
       and not public.timora_has_staff_permission('publish_advertisements') then
      raise exception 'publishing permission required';
    end if;

    if (new.approved_by is not null or new.published_by is not null)
       and not public.timora_has_staff_permission('publish_advertisements') then
      raise exception 'publishing permission required to set approval history';
    end if;

    if (new.cost_paise is not null or new.budget_paise is not null)
       and not exists (
         select 1 from public.staff_roles sr
         where sr.user_id = auth.uid() and sr.role = 'admin'
       ) then
      raise exception 'only admins can set campaign cost and budget';
    end if;

    insert into public.staff_audit_log(actor_id, action, entity_type, entity_id, details)
    values (
      auth.uid(), 'campaign_created', 'ad_campaign', new.id::text,
      jsonb_build_object(
        'status', new.status,
        'placement', new.placement,
        'campaign_type', new.campaign_type
      )
    );
  else
    if new.created_by is distinct from old.created_by then
      raise exception 'campaign creator cannot be changed';
    end if;

    if (
      new.approved_by is distinct from old.approved_by
      or new.published_by is distinct from old.published_by
    ) and not public.timora_has_staff_permission('publish_advertisements') then
      raise exception 'publishing permission required to change approval history';
    end if;

    if (
      new.cost_paise is distinct from old.cost_paise
      or new.budget_paise is distinct from old.budget_paise
    ) and not exists (
      select 1 from public.staff_roles sr
      where sr.user_id = auth.uid() and sr.role = 'admin'
    ) then
      raise exception 'only admins can change campaign cost and budget';
    end if;

    if new.status is distinct from old.status
       and (
         old.status in ('approved', 'scheduled', 'live')
         or new.status in ('approved', 'scheduled', 'live')
       )
       and not public.timora_has_staff_permission('publish_advertisements') then
      raise exception 'publishing permission required for this campaign status transition';
    end if;

    if new.status is distinct from old.status
       or new.advertiser_id is distinct from old.advertiser_id then
      insert into public.staff_audit_log(actor_id, action, entity_type, entity_id, details)
      values (
        auth.uid(), 'campaign_updated', 'ad_campaign', new.id::text,
        jsonb_build_object(
          'old_status', old.status,
          'new_status', new.status,
          'placement', new.placement
        )
      );
    end if;
  end if;

  new.updated_at := now();
  return new;
end
$function$;
drop trigger if exists timora_guard_campaign_publishing on public.ad_campaigns;
create trigger timora_guard_campaign_publishing
before insert or update on public.ad_campaigns
for each row execute function public.timora_guard_campaign_publishing();

create or replace function public.timora_guard_marketing_publishing()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
  if auth.uid() is null then raise exception 'authentication required'; end if;
  if tg_op = 'INSERT' then
    if new.created_by <> auth.uid() then raise exception 'created_by must match the signed-in user'; end if;
    if new.status not in ('draft','pending_approval','rejected') and not public.timora_has_staff_permission('publish_marketing_content') then
      raise exception 'marketing publishing permission required';
    end if;
    if new.approved_by is not null and not public.timora_has_staff_permission('publish_marketing_content') then
      raise exception 'marketing publishing permission required to set approval history';
    end if;
  else
    if new.created_by is distinct from old.created_by then raise exception 'content creator cannot be changed'; end if;
    if new.approved_by is distinct from old.approved_by and not public.timora_has_staff_permission('publish_marketing_content') then
      raise exception 'marketing publishing permission required to change approval history';
    end if;
    if new.status is distinct from old.status and new.status in ('approved','scheduled','published')
      and not public.timora_has_staff_permission('publish_marketing_content') then
      raise exception 'marketing publishing permission required';
    end if;
  end if;
  if tg_op = 'INSERT' then
    insert into public.staff_audit_log(actor_id, action, entity_type, entity_id, details)
    values (auth.uid(), 'marketing_content_created', 'marketing_content', new.id::text,
      jsonb_build_object('status', new.status, 'content_type', new.content_type));
  elsif new.status is distinct from old.status then
    insert into public.staff_audit_log(actor_id, action, entity_type, entity_id, details)
    values (auth.uid(), 'marketing_content_status_changed', 'marketing_content', new.id::text,
      jsonb_build_object('old_status', old.status, 'new_status', new.status));
  end if;
  new.updated_at := now();
  return new;
end
$function$;
drop trigger if exists timora_guard_marketing_publishing on public.marketing_content;
create trigger timora_guard_marketing_publishing
before insert or update on public.marketing_content
for each row execute function public.timora_guard_marketing_publishing();

create or replace function public.timora_campaign_is_public(p_campaign_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $function$
  select exists (
    select 1
    from public.ad_campaigns c
    join public.advertisers a on a.id = c.advertiser_id
    where c.id = p_campaign_id
      and a.status = 'active'
      and c.status in ('approved','scheduled','live')
      and (c.starts_at is null or c.starts_at <= now())
      and (c.ends_at is null or c.ends_at > now())
  );
$function$;
revoke all on function public.timora_campaign_is_public(uuid) from public;
grant execute on function public.timora_campaign_is_public(uuid) to anon, authenticated;



drop policy if exists "Authorized staff manage advertisers" on public.advertisers;
create policy "Authorized staff manage advertisers" on public.advertisers for all to authenticated
using (public.timora_has_staff_permission('manage_advertisers'))
with check (public.timora_has_staff_permission('manage_advertisers'));

drop policy if exists "Public can read active ad campaigns" on public.ad_campaigns;
-- Public users must not read the underlying table because it contains internal budget,
-- cost, approval and staff fields. Expose only safe creative fields through a view.
drop policy if exists "Authorized staff read campaigns" on public.ad_campaigns;
create policy "Authorized staff read campaigns" on public.ad_campaigns for select to authenticated
using (public.timora_has_staff_permission('manage_advertisements') or public.timora_has_staff_permission('view_advertisement_analytics'));
drop policy if exists "Authorized staff create campaigns" on public.ad_campaigns;
create policy "Authorized staff create campaigns" on public.ad_campaigns for insert to authenticated
with check (
  created_by = auth.uid()
  and public.timora_has_staff_permission('manage_advertisements')
);
drop policy if exists "Authorized staff update campaigns" on public.ad_campaigns;
create policy "Authorized staff update campaigns" on public.ad_campaigns for update to authenticated
using (public.timora_has_staff_permission('manage_advertisements'))
with check (public.timora_has_staff_permission('manage_advertisements'));

drop policy if exists "Authorized staff read ad events" on public.ad_events;
create policy "Authorized staff read ad events" on public.ad_events for select to authenticated
using (public.timora_has_staff_permission('view_advertisement_analytics'));
drop policy if exists "Authorized staff manage marketing content" on public.marketing_content;
create policy "Authorized staff manage marketing content" on public.marketing_content for all to authenticated
using (public.timora_has_staff_permission('manage_marketing_content'))
with check (public.timora_has_staff_permission('manage_marketing_content'));

-- Add media-type support to Timora campaign creatives (images, GIFs and video).

alter table public.ad_campaigns
  add column if not exists media_type text not null default 'image'
  check (media_type in ('image', 'video'));

-- Append media_type to the existing public-safe view to preserve existing column order.
create or replace view public.ad_public_campaigns
with (security_barrier = true)
as
select c.id, c.campaign_type, c.placement, c.headline, c.description,
       c.image_url, c.destination_url, c.product_id, c.starts_at, c.ends_at,
       a.advertiser_type, c.media_type
from public.ad_campaigns c
join public.advertisers a on a.id = c.advertiser_id
where public.timora_campaign_is_public(c.id);

revoke all privileges on table public.ad_public_campaigns from public, anon, authenticated;
grant select on table public.ad_public_campaigns to anon, authenticated;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'ad-creatives',
  'ad-creatives',
  true,
  52428800,
  array[
    'image/jpeg','image/png','image/webp','image/avif','image/gif',
    'video/mp4','video/webm','video/quicktime','video/ogg'
  ]
)
on conflict (id) do update set
  public = excluded.public,
  file_size_limit = excluded.file_size_limit,
  allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "Authorized staff upload ad creatives" on storage.objects;
create policy "Authorized staff upload ad creatives" on storage.objects
for insert to authenticated
with check (
  bucket_id = 'ad-creatives'
  and (public.timora_has_staff_permission('manage_advertisements') or public.timora_has_staff_permission('manage_marketing_content'))
  and lower(storage.extension(name)) in ('jpg','jpeg','png','webp','avif','gif','mp4','webm','mov','ogv')
);

drop policy if exists "Authorized staff update ad creatives" on storage.objects;
create policy "Authorized staff update ad creatives" on storage.objects
for update to authenticated
using (bucket_id = 'ad-creatives' and (public.timora_has_staff_permission('manage_advertisements') or public.timora_has_staff_permission('manage_marketing_content')))
with check (
  bucket_id = 'ad-creatives'
  and (public.timora_has_staff_permission('manage_advertisements') or public.timora_has_staff_permission('manage_marketing_content'))
  and lower(storage.extension(name)) in ('jpg','jpeg','png','webp','avif','gif','mp4','webm','mov','ogv')
);

drop policy if exists "Authorized staff delete ad creatives" on storage.objects;
create policy "Authorized staff delete ad creatives" on storage.objects
for delete to authenticated
using (bucket_id = 'ad-creatives' and (public.timora_has_staff_permission('manage_advertisements') or public.timora_has_staff_permission('manage_marketing_content')));insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'ad-creatives',
  'ad-creatives',
  true,
  104857600,
  array[
    'image/jpeg','image/png','image/webp','image/avif','image/gif',
    'video/mp4','video/webm','video/quicktime','video/ogg'
  ]
)
on conflict (id) do update set
  public = excluded.public,
  file_size_limit = excluded.file_size_limit,
  allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "Authorized staff upload ad creatives" on storage.objects;
create policy "Authorized staff upload ad creatives" on storage.objects
for insert to authenticated
with check (
  bucket_id = 'ad-creatives'
  and (public.timora_has_staff_permission('manage_advertisements') or public.timora_has_staff_permission('manage_marketing_content'))
  and lower(storage.extension(name)) in ('jpg','jpeg','png','webp','avif','gif','mp4','webm','mov','ogv')
);

drop policy if exists "Authorized staff update ad creatives" on storage.objects;
create policy "Authorized staff update ad creatives" on storage.objects
for update to authenticated
using (bucket_id = 'ad-creatives' and (public.timora_has_staff_permission('manage_advertisements') or public.timora_has_staff_permission('manage_marketing_content')))
with check (
  bucket_id = 'ad-creatives'
  and (public.timora_has_staff_permission('manage_advertisements') or public.timora_has_staff_permission('manage_marketing_content'))
  and lower(storage.extension(name)) in ('jpg','jpeg','png','webp','avif','gif','mp4','webm','mov','ogv')
);

drop policy if exists "Authorized staff delete ad creatives" on storage.objects;
create policy "Authorized staff delete ad creatives" on storage.objects
for delete to authenticated
using (bucket_id = 'ad-creatives' and (public.timora_has_staff_permission('manage_advertisements') or public.timora_has_staff_permission('manage_marketing_content')));

-- Allow the .ogg extension as well as .ogv for video/ogg uploads.
-- Safe to re-run: policies are replaced with the same permission-gated rules.

drop policy if exists "Authorized staff upload ad creatives" on storage.objects;
create policy "Authorized staff upload ad creatives"
on storage.objects
for insert to authenticated
with check (
  bucket_id = 'ad-creatives'
  and (
    public.timora_has_staff_permission('manage_advertisements')
    or public.timora_has_staff_permission('manage_marketing_content')
  )
  and lower(storage.extension(name)) in (
    'jpg','jpeg','png','webp','avif','gif',
    'mp4','webm','mov','ogv','ogg'
  )
);

drop policy if exists "Authorized staff update ad creatives" on storage.objects;
create policy "Authorized staff update ad creatives"
on storage.objects
for update to authenticated
using (
  bucket_id = 'ad-creatives'
  and (
    public.timora_has_staff_permission('manage_advertisements')
    or public.timora_has_staff_permission('manage_marketing_content')
  )
)
with check (
  bucket_id = 'ad-creatives'
  and (
    public.timora_has_staff_permission('manage_advertisements')
    or public.timora_has_staff_permission('manage_marketing_content')
  )
  and lower(storage.extension(name)) in (
    'jpg','jpeg','png','webp','avif','gif',
    'mp4','webm','mov','ogv','ogg'
  )
);

-- Keep campaign destinations compatible with the admin form while rejecting unsafe or malformed values.
-- Internal destinations must be local absolute paths and use the same safe character set
-- enforced by the campaign editor. External destinations must be non-empty HTTPS URLs.
alter table public.ad_campaigns
  drop constraint if exists ad_campaign_destination_valid;

alter table public.ad_campaigns
  add constraint ad_campaign_destination_valid
  check (
    (destination_url ~* '^https://[^[:space:]]+$')
    or (
      destination_url !~ '^//'
      and destination_url ~ '^/[A-Za-z0-9/_?&=.%#-]*$'
    )
  );

create or replace function public.record_ad_event(
  p_event_key uuid,
  p_campaign_id uuid,
  p_event_type text,
  p_placement text,
  p_product_id uuid default null,
  p_order_id uuid default null,
  p_click_id uuid default null,
  p_session_key text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_campaign public.ad_campaigns%rowtype;
  v_order public.orders%rowtype;
  v_click_id uuid;
  v_value_paise bigint := null;
  v_rows integer := 0;
  v_recent_count integer := 0;
  v_window interval;
  v_limit integer;
begin
  if p_event_key is null or p_campaign_id is null then
    raise exception 'event and campaign IDs are required';
  end if;

  if p_event_type is null or p_event_type not in ('impression','click','add_to_cart','purchase') then
    raise exception 'invalid ad event type';
  end if;

  if p_placement is null or p_placement not in (
    'homepage_hero','featured_product','category_banner','deals_banner','homepage_secondary'
  ) then
    raise exception 'invalid ad placement';
  end if;

  if p_session_key is null or p_session_key !~ '^[A-Za-z0-9_-]{8,100}$' then
    raise exception 'a valid advertising session key is required';
  end if;

  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended('timora-ad:' || p_session_key, 0)
  );

  select * into v_campaign
  from public.ad_campaigns
  where id = p_campaign_id;

  if not found or v_campaign.placement <> p_placement
    or (p_event_type <> 'purchase' and not public.timora_campaign_is_public(p_campaign_id)) then
    raise exception 'campaign is not available for this placement';
  end if;

  if p_event_type <> 'purchase' then
    if p_order_id is not null then
      raise exception 'order IDs are only accepted for purchase events';
    end if;

    if p_event_type = 'add_to_cart' then
      if p_click_id is null then
        raise exception 'add-to-cart attribution requires a campaign click';
      end if;
      if v_campaign.product_id is not null and p_product_id is distinct from v_campaign.product_id then
        raise exception 'product does not match the campaign';
      end if;
      if not exists (
        select 1
        from public.ad_events click_event
        where click_event.campaign_id = p_campaign_id
          and click_event.event_type = 'click'
          and click_event.click_id = p_click_id
          and click_event.session_key = p_session_key
          and click_event.occurred_at >= now() - interval '30 days'
          and click_event.occurred_at <= now()
      ) then
        return jsonb_build_object('recorded', false, 'reason', 'no_eligible_session_click');
      end if;
    elsif v_campaign.product_id is not null
      and p_product_id is not null
      and p_product_id <> v_campaign.product_id then
      raise exception 'product does not match the campaign';
    end if;

    v_window := case
      when p_event_type = 'impression' then interval '10 minutes'
      when p_event_type = 'click' then interval '10 minutes'
      else interval '1 hour'
    end;
    v_limit := case
      when p_event_type = 'impression' then 60
      when p_event_type = 'click' then 20
      else 30
    end;

    select count(*)::integer into v_recent_count
    from public.ad_events
    where campaign_id = p_campaign_id
      and session_key = p_session_key
      and event_type = p_event_type
      and occurred_at >= now() - v_window;

    if v_recent_count >= v_limit then
      return jsonb_build_object('recorded', false, 'reason', 'session_event_limit_reached');
    end if;

    v_click_id := case
      when p_event_type = 'click' then coalesce(p_click_id, p_event_key)
      else p_click_id
    end;
  else
    if v_campaign.campaign_type = 'external_ad'
      or exists (
        select 1 from public.advertisers a
        where a.id = v_campaign.advertiser_id
          and a.advertiser_type = 'external'
      ) then
      return jsonb_build_object('recorded', false, 'reason', 'external_ad_purchase_tracking_not_supported');
    end if;

    if auth.uid() is null or p_order_id is null or p_click_id is null then
      return jsonb_build_object('recorded', false, 'reason', 'purchase_requires_authenticated_order_and_click');
    end if;

    select * into v_order
    from public.orders
    where id = p_order_id
      and customer_id = auth.uid();

    if not found or v_order.payment_status <> 'paid' or v_order.order_status = 'cancelled'
      or (v_order.payment_provider = 'cod' and v_order.cod_collected_at is null)
      or (v_order.payment_provider <> 'cod' and v_order.payment_verified_at is null) then
      return jsonb_build_object('recorded', false, 'reason', 'order_not_confirmed_paid');
    end if;

    if v_campaign.product_id is not null and not exists (
      select 1
      from public.order_items oi
      where oi.order_id = v_order.id
        and oi.product_id = v_campaign.product_id
    ) then
      return jsonb_build_object('recorded', false, 'reason', 'campaign_product_not_in_order');
    end if;

    if not exists (
      select 1
      from public.ad_events click_event
      where click_event.campaign_id = p_campaign_id
        and click_event.event_type = 'click'
        and click_event.click_id = p_click_id
        and click_event.session_key = p_session_key
        and click_event.occurred_at >= now() - interval '30 days'
        and click_event.occurred_at <= now()
    ) then
      return jsonb_build_object('recorded', false, 'reason', 'no_eligible_click');
    end if;

    v_click_id := p_click_id;
    if v_campaign.product_id is not null then
      select coalesce(sum(oi.line_total_paise), 0)::bigint into v_value_paise
      from public.order_items oi
      where oi.order_id = v_order.id
        and oi.product_id = v_campaign.product_id;
    else
      v_value_paise := greatest(0, v_order.total_paise);
    end if;
  end if;

  insert into public.ad_events (
    event_key, campaign_id, event_type, placement, product_id, order_id,
    click_id, session_key, value_paise
  ) values (
    p_event_key, p_campaign_id, p_event_type, p_placement, p_product_id, p_order_id,
    v_click_id, p_session_key, v_value_paise
  )
  on conflict do nothing;

  get diagnostics v_rows = row_count;
  return jsonb_build_object('recorded', v_rows = 1);
end
$function$;

revoke all on function public.record_ad_event(uuid,uuid,text,text,uuid,uuid,uuid,text) from public;
grant execute on function public.record_ad_event(uuid,uuid,text,text,uuid,uuid,uuid,text) to anon, authenticated;

create table if not exists public.order_ad_attributions (
  order_id uuid primary key references public.orders(id) on delete cascade,
  campaign_id uuid not null references public.ad_campaigns(id) on delete cascade,
  click_id uuid not null,
  session_key text not null,
  placement text not null,
  product_id uuid,
  created_at timestamptz not null default now()
);

alter table public.order_ad_attributions enable row level security;
revoke all on table public.order_ad_attributions from public, anon, authenticated;

create index if not exists order_ad_attributions_campaign_idx
  on public.order_ad_attributions (campaign_id, created_at desc);

create unique index if not exists ad_events_one_purchase_per_order_idx
  on public.ad_events (order_id)
  where event_type = 'purchase' and order_id is not null;

create or replace function public.attach_my_order_ad_attribution(
  p_order_id uuid,
  p_campaign_id uuid,
  p_click_id uuid,
  p_session_key text,
  p_placement text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_order public.orders%rowtype;
  v_click public.ad_events%rowtype;
  v_campaign public.ad_campaigns%rowtype;
begin
  if auth.uid() is null then
    raise exception 'authentication required';
  end if;
  if p_order_id is null or p_campaign_id is null or p_click_id is null then
    raise exception 'order and campaign click details are required';
  end if;
  if p_session_key is null or p_session_key !~ '^[A-Za-z0-9_-]{8,100}$' then
    raise exception 'invalid advertising session';
  end if;
  if p_placement is null or p_placement not in (
    'homepage_hero','featured_product','category_banner','deals_banner','homepage_secondary'
  ) then
    raise exception 'invalid advertising placement';
  end if;

  select * into v_order
  from public.orders
  where id = p_order_id
    and customer_id = auth.uid()
    and created_at >= now() - interval '30 days';
  if not found then
    return jsonb_build_object('attached', false, 'reason', 'order_not_owned_or_outside_window');
  end if;

  select * into v_campaign
  from public.ad_campaigns
  where id = p_campaign_id
    and placement = p_placement
    and campaign_type <> 'external_ad';
  if not found then
    return jsonb_build_object('attached', false, 'reason', 'campaign_not_eligible');
  end if;

  select * into v_click
  from public.ad_events
  where campaign_id = p_campaign_id
    and event_type = 'click'
    and click_id = p_click_id
    and session_key = p_session_key
    and placement = p_placement
    and occurred_at >= now() - interval '30 days'
    and occurred_at <= now()
  order by occurred_at desc
  limit 1;

  if not found then
    return jsonb_build_object('attached', false, 'reason', 'no_matching_campaign_click');
  end if;

  insert into public.order_ad_attributions (
    order_id, campaign_id, click_id, session_key, placement, product_id
  ) values (
    p_order_id, p_campaign_id, p_click_id, p_session_key, p_placement, v_campaign.product_id
  )
  on conflict (order_id) do nothing;

  return jsonb_build_object('attached', found, 'order_id', p_order_id);
end
$function$;

revoke all on function public.attach_my_order_ad_attribution(uuid,uuid,uuid,text,text) from public, anon;
grant execute on function public.attach_my_order_ad_attribution(uuid,uuid,uuid,text,text) to authenticated;

create or replace function public.record_paid_order_ad_attribution()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_attribution public.order_ad_attributions%rowtype;
  v_value_paise bigint;
begin
  if new.payment_status <> 'paid'
    or old.payment_status is not distinct from new.payment_status then
    return new;
  end if;

  select * into v_attribution
  from public.order_ad_attributions
  where order_id = new.id;
  if not found then
    return new;
  end if;

  if new.order_status = 'cancelled'
    or (new.payment_provider = 'cod' and new.cod_collected_at is null)
    or (new.payment_provider <> 'cod' and new.payment_verified_at is null) then
    return new;
  end if;

  if v_attribution.product_id is not null then
    select coalesce(sum(oi.line_total_paise), 0)::bigint into v_value_paise
    from public.order_items oi
    where oi.order_id = new.id
      and oi.product_id = v_attribution.product_id;
    if v_value_paise = 0 then
      return new;
    end if;
  else
    v_value_paise := greatest(0, new.total_paise);
  end if;

  insert into public.ad_events (
    event_key, campaign_id, event_type, placement, product_id, order_id,
    click_id, session_key, value_paise
  ) values (
    gen_random_uuid(), v_attribution.campaign_id, 'purchase', v_attribution.placement,
    v_attribution.product_id, new.id, v_attribution.click_id,
    v_attribution.session_key, v_value_paise
  )
  on conflict do nothing;

  return new;
end
$function$;

revoke all on function public.record_paid_order_ad_attribution() from public, anon, authenticated;

drop trigger if exists on_order_paid_record_ad_attribution on public.orders;
create trigger on_order_paid_record_ad_attribution
after update of payment_status on public.orders
for each row
execute function public.record_paid_order_ad_attribution();

alter table public.ad_campaigns
  alter column image_url drop not null;

alter table public.ad_campaigns
  drop constraint if exists ad_campaign_creative_required_before_submission;

alter table public.ad_campaigns
  add constraint ad_campaign_creative_required_before_submission
  check (status = 'draft' or image_url is not null);
-- Require publishing permission to alter the content of any approved or public campaign.
create or replace function public.timora_guard_campaign_publishing()
returns trigger
language plpgsql
security definer
set search_path to ''
as $function$
begin
  if auth.uid() is null then
    raise exception 'authentication required';
  end if;

  if tg_op = 'INSERT' then
    if new.created_by <> auth.uid() then
      raise exception 'created_by must match the signed-in user';
    end if;

    if new.status not in ('draft', 'pending_approval')
       and not public.timora_has_staff_permission('publish_advertisements') then
      raise exception 'publishing permission required';
    end if;

    if (new.approved_by is not null or new.published_by is not null)
       and not public.timora_has_staff_permission('publish_advertisements') then
      raise exception 'publishing permission required to set approval history';
    end if;

    if (new.cost_paise is not null or new.budget_paise is not null)
       and not exists (
         select 1 from public.staff_roles sr
         where sr.user_id = auth.uid() and sr.role = 'admin'
       ) then
      raise exception 'only admins can set campaign cost and budget';
    end if;

    insert into public.staff_audit_log
      (actor_id, action, entity_type, entity_id, details)
    values (
      auth.uid(), 'campaign_created', 'ad_campaign', new.id::text,
      jsonb_build_object(
        'status', new.status,
        'placement', new.placement,
        'campaign_type', new.campaign_type
      )
    );

  else
    if new.created_by is distinct from old.created_by then
      raise exception 'campaign creator cannot be changed';
    end if;

    if (
      new.approved_by is distinct from old.approved_by
      or new.published_by is distinct from old.published_by
    ) and not public.timora_has_staff_permission('publish_advertisements') then
      raise exception 'publishing permission required to change approval history';
    end if;

    if (
      new.cost_paise is distinct from old.cost_paise
      or new.budget_paise is distinct from old.budget_paise
    ) and not exists (
      select 1 from public.staff_roles sr
      where sr.user_id = auth.uid() and sr.role = 'admin'
    ) then
      raise exception 'only admins can change campaign cost and budget';
    end if;

    -- A manager may create and edit drafts, but changing live/approved/scheduled
    -- creative or destination is a publishing action and needs publish permission.
    if old.status in ('approved', 'scheduled', 'live')
       and (
         new.advertiser_id is distinct from old.advertiser_id
         or new.campaign_type is distinct from old.campaign_type
         or new.placement is distinct from old.placement
         or new.headline is distinct from old.headline
         or new.description is distinct from old.description
         or new.image_url is distinct from old.image_url
         or new.media_type is distinct from old.media_type
         or new.destination_url is distinct from old.destination_url
         or new.product_id is distinct from old.product_id
         or new.starts_at is distinct from old.starts_at
         or new.ends_at is distinct from old.ends_at
       )
       and not public.timora_has_staff_permission('publish_advertisements') then
      raise exception 'publishing permission required to change an approved or live campaign';
    end if;

    if new.status is distinct from old.status
       and (
         old.status in ('approved', 'scheduled', 'live')
         or new.status in ('approved', 'scheduled', 'live')
       )
       and not public.timora_has_staff_permission('publish_advertisements') then
      raise exception 'publishing permission required for this campaign status transition';
    end if;

    if new.status is distinct from old.status
       or new.advertiser_id is distinct from old.advertiser_id
       or new.campaign_type is distinct from old.campaign_type
       or new.placement is distinct from old.placement
       or new.headline is distinct from old.headline
       or new.description is distinct from old.description
       or new.image_url is distinct from old.image_url
       or new.media_type is distinct from old.media_type
       or new.destination_url is distinct from old.destination_url
       or new.product_id is distinct from old.product_id
       or new.starts_at is distinct from old.starts_at
       or new.ends_at is distinct from old.ends_at then
      insert into public.staff_audit_log
        (actor_id, action, entity_type, entity_id, details)
      values (
        auth.uid(), 'campaign_updated', 'ad_campaign', new.id::text,
        jsonb_build_object(
          'old_status', old.status,
          'new_status', new.status,
          'placement', new.placement
        )
      );
    end if;
  end if;

  new.updated_at := now();
  return new;
end
$function$;

revoke all on function public.timora_guard_campaign_publishing() from public, anon, authenticated;

-- Admins and explicitly authorized advertising staff can permanently delete archived/paused campaigns.
-- Analytics events for that campaign are removed in the same transaction because they cannot outlive it.
create or replace function public.delete_ad_campaign(p_campaign_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_status text;
begin
  if not public.timora_has_staff_permission('manage_advertisements') then
    raise exception 'You do not have permission to manage advertising campaigns'
      using errcode = '42501';
  end if;

  select c.status into v_status
  from public.ad_campaigns c
  where c.id = p_campaign_id
  for update;

  if not found then
    raise exception 'Campaign not found' using errcode = 'P0002';
  end if;

  if v_status in ('live', 'scheduled', 'approved') then
    raise exception 'Pause or archive this campaign before deleting it'
      using errcode = '55000';
  end if;

  delete from public.ad_events where campaign_id = p_campaign_id;
  delete from public.ad_campaigns where id = p_campaign_id;

  if not found then
    raise exception 'Campaign was not deleted' using errcode = 'P0002';
  end if;
end;
$$;

revoke all on function public.delete_ad_campaign(uuid) from public, anon;
grant execute on function public.delete_ad_campaign(uuid) to authenticated;

drop policy if exists "Authorized staff delete non-live campaigns" on public.ad_campaigns;

create or replace function public.get_advertising_analytics(
  p_from date default (current_date - 29),
  p_to date default current_date
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $function$
declare
  v_result jsonb;
  v_start timestamptz;
  v_end timestamptz;
begin
  if auth.uid() is null or not public.timora_has_staff_permission('view_advertisement_analytics') then
    raise exception 'advertising analytics permission required';
  end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 365 then
    raise exception 'invalid analytics date range';
  end if;
  v_start := p_from::timestamptz;
  v_end := (p_to + 1)::timestamptz;

  select coalesce(jsonb_agg(jsonb_build_object(
    'campaign_id', c.id,
    'campaign_name', c.campaign_name,
    'advertiser_name', a.business_name,
    'placement', c.placement,
    'status', c.status,
    'impressions', coalesce(e.impressions, 0),
    'clicks', coalesce(e.clicks, 0),
    'add_to_cart', coalesce(e.add_to_cart, 0),
    'purchases', coalesce(e.purchases, 0),
    'attributed_revenue_paise', coalesce(e.attributed_revenue_paise, 0),
    'ctr_percent', case when coalesce(e.impressions, 0) = 0 then 0 else round(coalesce(e.clicks, 0)::numeric * 100 / e.impressions, 2) end
  ) order by c.created_at desc), '[]'::jsonb)
  into v_result
  from public.ad_campaigns c
  join public.advertisers a on a.id = c.advertiser_id
  left join lateral (
    select
      count(*) filter (where event_type = 'impression')::bigint as impressions,
      count(*) filter (where event_type = 'click')::bigint as clicks,
      count(*) filter (where event_type = 'add_to_cart')::bigint as add_to_cart,
      count(*) filter (where event_type = 'purchase')::bigint as purchases,
      coalesce(sum(value_paise) filter (where event_type = 'purchase'), 0)::bigint as attributed_revenue_paise
    from public.ad_events ev
    where ev.campaign_id = c.id and ev.occurred_at >= v_start and ev.occurred_at < v_end
  ) e on true;

  return jsonb_build_object('from', p_from, 'to', p_to, 'campaigns', v_result);
end
$function$;
revoke all on function public.get_advertising_analytics(date,date) from public;
grant execute on function public.get_advertising_analytics(date,date) to authenticated;



drop view if exists public.ad_public_campaigns;
drop view if exists public.ad_advertiser_options;
drop policy if exists "Public may read live campaign rows" on public.ad_campaigns;
drop policy if exists "Public may read advertisers for live campaigns" on public.advertisers;
create policy advertiser_options_staff on public.advertisers for select to authenticated using(public.timora_has_staff_permission('manage_advertisements') or public.timora_has_staff_permission('manage_advertisers'));
create view public.ad_advertiser_options with(security_invoker=true) as select id,advertiser_type,business_name,status from public.advertisers;
grant select on public.ad_advertiser_options to authenticated;
revoke all on function public.timora_campaign_is_public(uuid) from public,anon,authenticated;
revoke all on function public.timora_guard_campaign_publishing(),public.timora_guard_marketing_publishing() from public,anon,authenticated;
create schema timora_public_api;
revoke all on schema timora_public_api from public,anon,authenticated;
grant usage on schema timora_public_api to anon,authenticated;
create function timora_public_api.public_campaigns()
returns table(id uuid,campaign_type text,placement text,headline text,description text,image_url text,destination_url text,product_id uuid,starts_at timestamptz,ends_at timestamptz,advertiser_type text,media_type text)
language sql stable security definer set search_path='' as $$
select c.id,c.campaign_type,c.placement,c.headline,c.description,c.image_url,c.destination_url,c.product_id,c.starts_at,c.ends_at,a.advertiser_type,c.media_type from public.ad_campaigns c join public.advertisers a on a.id=c.advertiser_id where public.timora_campaign_is_public(c.id)
$$;
revoke all on function timora_public_api.public_campaigns() from public,anon,authenticated;
grant execute on function timora_public_api.public_campaigns() to anon,authenticated;
create view public.ad_public_campaigns with(security_invoker=true) as select * from timora_public_api.public_campaigns();
revoke all on public.ad_public_campaigns from public,anon,authenticated;
grant select on public.ad_public_campaigns to anon,authenticated;
alter function public.record_ad_event(uuid,uuid,text,text,uuid,uuid,uuid,text) set schema timora_public_api;
revoke all on function timora_public_api.record_ad_event(uuid,uuid,text,text,uuid,uuid,uuid,text) from public,anon,authenticated;
grant execute on function timora_public_api.record_ad_event(uuid,uuid,text,text,uuid,uuid,uuid,text) to anon,authenticated;
create function public.record_ad_event(p_event_key uuid,p_campaign_id uuid,p_event_type text,p_placement text,p_product_id uuid default null,p_order_id uuid default null,p_click_id uuid default null,p_session_key text default null) returns jsonb language sql security invoker set search_path='' as $$select timora_public_api.record_ad_event(p_event_key,p_campaign_id,p_event_type,p_placement,p_product_id,p_order_id,p_click_id,p_session_key)$$;
revoke all on function public.record_ad_event(uuid,uuid,text,text,uuid,uuid,uuid,text) from public;
grant execute on function public.record_ad_event(uuid,uuid,text,text,uuid,uuid,uuid,text) to anon,authenticated;
alter function public.attach_my_order_ad_attribution(uuid,uuid,uuid,text,text) set schema private;
revoke all on function private.attach_my_order_ad_attribution(uuid,uuid,uuid,text,text) from public,anon,authenticated;
grant execute on function private.attach_my_order_ad_attribution(uuid,uuid,uuid,text,text) to authenticated;
create function public.attach_my_order_ad_attribution(p_order_id uuid,p_campaign_id uuid,p_click_id uuid,p_session_key text,p_placement text) returns jsonb language sql security invoker set search_path='' as $$select private.attach_my_order_ad_attribution(p_order_id,p_campaign_id,p_click_id,p_session_key,p_placement)$$;
revoke all on function public.attach_my_order_ad_attribution(uuid,uuid,uuid,text,text) from public,anon;
grant execute on function public.attach_my_order_ad_attribution(uuid,uuid,uuid,text,text) to authenticated;
alter function public.get_advertising_analytics(date,date) set schema private;
revoke all on function private.get_advertising_analytics(date,date) from public,anon,authenticated;
grant execute on function private.get_advertising_analytics(date,date) to authenticated;
create function public.get_advertising_analytics(p_from date default(current_date-29),p_to date default current_date) returns jsonb language sql security invoker set search_path='' as $$select private.get_advertising_analytics(p_from,p_to)$$;
revoke all on function public.get_advertising_analytics(date,date) from public,anon;
grant execute on function public.get_advertising_analytics(date,date) to authenticated;
alter function public.delete_ad_campaign(uuid) set schema private;
revoke all on function private.delete_ad_campaign(uuid) from public,anon,authenticated;
grant execute on function private.delete_ad_campaign(uuid) to authenticated;
create function public.delete_ad_campaign(p_campaign_id uuid) returns void language sql security invoker set search_path='' as $$select private.delete_ad_campaign(p_campaign_id)$$;
revoke all on function public.delete_ad_campaign(uuid) from public,anon;
grant execute on function public.delete_ad_campaign(uuid) to authenticated;
create policy ad_attribution_private_deny on public.order_ad_attributions for all to authenticated using(false) with check(false);
create table public.newsletter_subscribers(id uuid primary key default gen_random_uuid(),email text not null unique check(length(email)<=254),consented_at timestamptz not null default now(),created_at timestamptz not null default now());
alter table public.newsletter_subscribers enable row level security;
revoke all on public.newsletter_subscribers from public,anon,authenticated;
grant select,insert on public.newsletter_subscribers to service_role;
create policy newsletter_deny_clients on public.newsletter_subscribers for all to authenticated using(false) with check(false);
create function public.subscribe_newsletter(p_email text) returns text language plpgsql security invoker set search_path='' as $$
declare e text:=lower(btrim(p_email)); n integer;
begin
if e is null or length(e)>254 or e !~ '^[^[:space:]@]+@[^[:space:]@]+[.][^[:space:]@]+$' then raise exception 'Invalid email'; end if;
insert into public.newsletter_subscribers(email) values(e) on conflict(email) do nothing;
get diagnostics n=row_count;
return case when n=1 then 'subscribed' else 'already_subscribed' end;
end;$$;
revoke all on function public.subscribe_newsletter(text) from public,anon,authenticated;
grant execute on function public.subscribe_newsletter(text) to service_role;
create function private.notify_order_change() returns trigger language plpgsql security definer set search_path='' as $$
declare event text; heading text; detail text;
begin
 if tg_op='INSERT' then event:='order_placed'; heading:='Order placed'; detail:='Your order was recorded.';
 elsif new.payment_status='paid' and old.payment_status is distinct from new.payment_status then event:='payment_confirmed'; heading:='Payment confirmed'; detail:='Your payment was marked verified.';
 elsif new.order_status is distinct from old.order_status then
 event:='order_'||new.order_status; heading:='Order update'; detail:='Your order is now '||replace(new.order_status,'_',' ')||'.';
 elsif new.tracking_number is distinct from old.tracking_number then event:='tracking_updated'; heading:='Tracking updated'; detail:='Your shipment tracking information has changed.';
 else return new; end if;
 if event in ('order_placed','payment_confirmed','order_confirmed','order_processing','order_shipped','order_delivered','order_cancelled','tracking_updated') then
 insert into public.customer_notifications(customer_id,notification_type,title,message,href,dedupe_key) values(new.customer_id,event,heading,detail,'/orders/'||new.id::text,'order:'||new.id::text||':'||event||case when event='tracking_updated' then ':'||md5(coalesce(new.tracking_number,'')) else '' end) on conflict(dedupe_key) do nothing;
 end if;
 return new;
end;$$;
revoke all on function private.notify_order_change() from public,anon,authenticated;
create trigger notify_order_change after insert or update of order_status,payment_status,tracking_number on public.orders for each row execute function private.notify_order_change();
commit;