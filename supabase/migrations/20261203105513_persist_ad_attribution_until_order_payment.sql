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
      and oi.product_id = v_attribution.product_id::text;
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
