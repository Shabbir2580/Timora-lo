-- Deliver staff/customer notification changes to open dashboards in real time.
-- RLS still restricts each subscriber to their own notification rows.
do $$
begin
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime'
      and schemaname = 'public'
      and tablename = 'customer_notifications'
  ) then
    alter publication supabase_realtime add table public.customer_notifications;
  end if;
end;
$$;

alter table public.customer_notifications replica identity full;
