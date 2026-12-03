-- Notify employees and admins about assignment and task-review workflow events.
alter table public.customer_notifications
  drop constraint if exists customer_notifications_notification_type_check;

alter table public.customer_notifications
  add constraint customer_notifications_notification_type_check
  check (notification_type = any (array[
    'order_placed','payment_confirmed','order_confirmed','order_processing',
    'order_shipped','order_delivered','order_cancelled','tracking_updated',
    'price_drop','back_in_stock','support_reply','task_assigned',
    'task_submitted','task_approved','task_changes_requested'
  ]));

create or replace function private.notify_employee_task_updates()
returns trigger
language plpgsql
security definer
set search_path to 'pg_catalog'
as $function$
declare
  v_admin record;
begin
  if tg_op = 'INSERT' then
    insert into public.customer_notifications (
      customer_id, notification_type, title, message, href, dedupe_key
    ) values (
      new.assigned_to,
      'task_assigned',
      'New work assigned',
      'You have been assigned: ' || left(new.title, 140),
      '/admin/tasks',
      'employee-task:' || new.id::text || ':assigned'
    )
    on conflict (dedupe_key) do nothing;

    return new;
  end if;

  if new.assigned_to is distinct from old.assigned_to then
    insert into public.customer_notifications (
      customer_id, notification_type, title, message, href, dedupe_key
    ) values (
      new.assigned_to,
      'task_assigned',
      'Work reassigned to you',
      'You are now assigned: ' || left(new.title, 140),
      '/admin/tasks',
      'employee-task:' || new.id::text || ':assigned:' || new.assigned_to::text
    )
    on conflict (dedupe_key) do nothing;
  end if;

  if new.status is distinct from old.status then
    if new.status = 'submitted' then
      for v_admin in
        select sr.user_id
        from public.staff_roles sr
        where sr.role = 'admin'
      loop
        insert into public.customer_notifications (
          customer_id, notification_type, title, message, href, dedupe_key
        ) values (
          v_admin.user_id,
          'task_submitted',
          'Work awaiting your review',
          'An employee submitted: ' || left(new.title, 140),
          '/admin/tasks',
          'employee-task:' || new.id::text || ':submitted:' ||
            coalesce(extract(epoch from new.submitted_at)::bigint::text, new.updated_at::text) ||
            ':' || v_admin.user_id::text
        )
        on conflict (dedupe_key) do nothing;
      end loop;
    elsif new.status = 'done' then
      insert into public.customer_notifications (
        customer_id, notification_type, title, message, href, dedupe_key
      ) values (
        new.assigned_to,
        'task_approved',
        'Your work was approved',
        'Your task is complete: ' || left(new.title, 140),
        '/admin/tasks',
        'employee-task:' || new.id::text || ':approved:' || new.updated_at::text
      )
      on conflict (dedupe_key) do nothing;
    elsif new.status = 'needs_changes' then
      insert into public.customer_notifications (
        customer_id, notification_type, title, message, href, dedupe_key
      ) values (
        new.assigned_to,
        'task_changes_requested',
        'Changes requested on your task',
        left(coalesce(nullif(new.review_note, ''), 'Please review the task instructions and update your submission.'), 160),
        '/admin/tasks',
        'employee-task:' || new.id::text || ':changes:' || new.updated_at::text
      )
      on conflict (dedupe_key) do nothing;
    end if;
  end if;

  return new;
end;
$function$;

revoke all on function private.notify_employee_task_updates() from public, anon, authenticated;

drop trigger if exists notify_employee_task_updates on public.employee_tasks;
create trigger notify_employee_task_updates
after insert or update of assigned_to, status on public.employee_tasks
for each row execute function private.notify_employee_task_updates();
