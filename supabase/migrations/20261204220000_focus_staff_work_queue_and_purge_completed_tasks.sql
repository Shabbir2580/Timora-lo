-- Keep the employee board lean and permanently remove approved task rows after 30 days.
-- Unfinished assignments are never removed by this housekeeping job.
create or replace function private.purge_expired_employee_tasks()
returns integer
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $function$
declare
  v_deleted integer := 0;
begin
  delete from public.customer_notifications n
  using public.employee_tasks t
  where t.status = 'done'
    and t.reviewed_at is not null
    and t.reviewed_at < now() - interval '30 days'
    and n.notification_type in ('task_assigned','task_submitted','task_approved','task_changes_requested')
    and n.dedupe_key like 'employee-task:' || t.id::text || ':%';

  delete from public.employee_tasks
  where status = 'done'
    and reviewed_at is not null
    and reviewed_at < now() - interval '30 days';

  get diagnostics v_deleted = row_count;
  return v_deleted;
end;
$function$;

revoke all on function private.purge_expired_employee_tasks() from public, anon, authenticated;

do $$
begin
  if exists (select 1 from cron.job where jobname = 'purge-expired-employee-tasks') then
    perform cron.unschedule('purge-expired-employee-tasks');
  end if;
end;
$$;

select cron.schedule(
  'purge-expired-employee-tasks',
  '15 3 * * *',
  $job$select private.purge_expired_employee_tasks();$job$
);
