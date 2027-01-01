-- Install automatic expiration for stale manual/COD reservations.
begin;
create extension if not exists pg_cron with schema pg_catalog;
select cron.schedule('timora-expire-stale-pending-orders','*/10 * * * *','select private.expire_stale_pending_orders();');
commit;
