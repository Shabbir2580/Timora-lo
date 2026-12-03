alter table public.ad_campaigns
  alter column image_url drop not null;

alter table public.ad_campaigns
  drop constraint if exists ad_campaign_creative_required_before_submission;

alter table public.ad_campaigns
  add constraint ad_campaign_creative_required_before_submission
  check (status = 'draft' or image_url is not null);