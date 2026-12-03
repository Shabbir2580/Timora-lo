-- Automatically release reservations for unpaid non-Razorpay orders after the 30-minute expiry window.
-- The admin orders page may still invoke the function on demand; this job makes cleanup independent of staff visits.

create extension if not exists pg_cron;

do $$
declare
  existing_job_id bigint;
begin
  select jobid into existing_job_id
  from cron.job
  where jobname = 'timora-expire-stale-pending-orders'
  limit 1;

  if existing_job_id is not null then
    perform cron.unschedule(existing_job_id);
  end if;

  perform cron.schedule(
    'timora-expire-stale-pending-orders',
    '*/5 * * * *',
    'select public.expire_stale_pending_orders();'
  );
end;
$$;
