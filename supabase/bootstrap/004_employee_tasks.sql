begin;
-- 202610150003_employee_tasks

create table if not exists public.employee_tasks (
  id uuid primary key default gen_random_uuid(),
  title text not null check (char_length(trim(title)) between 1 and 160),
  description text,
  assigned_to uuid not null references auth.users(id) on delete cascade,
  assigned_by uuid not null references auth.users(id) on delete restrict,
  status text not null default 'todo' check (status in ('todo', 'in_progress', 'done')),
  priority text not null default 'normal' check (priority in ('low', 'normal', 'high')),
  due_date date,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists employee_tasks_assigned_to_created_idx
  on public.employee_tasks (assigned_to, created_at desc);

alter table public.employee_tasks enable row level security;

drop policy if exists "Admins can view all employee tasks" on public.employee_tasks;
create policy "Admins can view all employee tasks" on public.employee_tasks
  for select to authenticated
  using (exists (select 1 from public.staff_roles sr where sr.user_id = auth.uid() and sr.role = 'admin'));

drop policy if exists "Employees can view their assigned tasks" on public.employee_tasks;
create policy "Employees can view their assigned tasks" on public.employee_tasks
  for select to authenticated
  using (assigned_to = auth.uid() and exists (select 1 from public.staff_roles sr where sr.user_id = auth.uid() and sr.role = 'employee'));

drop policy if exists "Admins can create employee tasks" on public.employee_tasks;
create policy "Admins can create employee tasks" on public.employee_tasks
  for insert to authenticated
  with check (
    assigned_by = auth.uid()
    and exists (select 1 from public.staff_roles sr where sr.user_id = auth.uid() and sr.role = 'admin')
    and exists (select 1 from public.staff_roles target where target.user_id = assigned_to and target.role = 'employee')
  );

drop policy if exists "Admins can update employee tasks" on public.employee_tasks;
create policy "Admins can update employee tasks" on public.employee_tasks
  for update to authenticated
  using (exists (select 1 from public.staff_roles sr where sr.user_id = auth.uid() and sr.role = 'admin'))
  with check (exists (select 1 from public.staff_roles sr where sr.user_id = auth.uid() and sr.role = 'admin'));

drop policy if exists "Employees can update their task progress" on public.employee_tasks;
create policy "Employees can update their task progress" on public.employee_tasks
  for update to authenticated
  using (assigned_to = auth.uid() and exists (select 1 from public.staff_roles sr where sr.user_id = auth.uid() and sr.role = 'employee'))
  with check (
    assigned_to = auth.uid()
    and exists (select 1 from public.staff_roles sr where sr.user_id = auth.uid() and sr.role = 'employee')
  );

grant select, insert, update on public.employee_tasks to authenticated;

-- 202610150004_lock_employee_task_fields

-- Employees may update only task status, not reassign tasks or edit task details.
revoke update on public.employee_tasks from authenticated;
grant update (status) on public.employee_tasks to authenticated;

-- 202610150007_employee_task_approval_and_names

-- Add an explicit employee submission / admin approval workflow.
alter table public.employee_tasks
  add column if not exists submitted_at timestamptz,
  add column if not exists reviewed_at timestamptz,
  add column if not exists reviewed_by uuid references auth.users(id) on delete set null,
  add column if not exists review_note text;

-- Replace the original three-state constraint while preserving existing task rows.
do $migration$
declare
  v_constraint record;
begin
  for v_constraint in
    select conname
    from pg_constraint
    where conrelid = 'public.employee_tasks'::regclass
      and contype = 'c'
      and pg_get_constraintdef(oid) ilike '%status%'
  loop
    execute format('alter table public.employee_tasks drop constraint %I', v_constraint.conname);
  end loop;
end
$migration$;

alter table public.employee_tasks
  add constraint employee_tasks_status_check
  check (status in ('todo', 'in_progress', 'submitted', 'needs_changes', 'done'));

create index if not exists employee_tasks_status_due_date_idx
  on public.employee_tasks (status, due_date);

-- Return authorized employees with a human-readable name. Auth metadata is optional;
-- the email prefix is a safe fallback when the account has no profile name.
create or replace function public.list_employee_task_members()
returns table (
  user_id uuid,
  email text,
  display_name text,
  role text,
  created_at timestamptz
)
language plpgsql
security definer
set search_path = ''
as $function$
begin
  if auth.uid() is null or not exists (
    select 1 from public.staff_roles sr
    where sr.user_id = auth.uid() and sr.role = 'admin'
  ) then
    raise exception 'Only administrators can list employee accounts.';
  end if;

  return query
  select
    u.id,
    coalesce(u.email, ''),
    coalesce(
      nullif(trim(coalesce(u.raw_user_meta_data ->> 'full_name', '')), ''),
      nullif(trim(coalesce(u.raw_user_meta_data ->> 'name', '')), ''),
      nullif(trim(concat_ws(' ', u.raw_user_meta_data ->> 'given_name', u.raw_user_meta_data ->> 'family_name')), ''),
      split_part(coalesce(u.email, 'Employee'), '@', 1)
    ),
    sr.role,
    sr.created_at
  from public.staff_roles sr
  join auth.users u on u.id = sr.user_id
  where sr.role = 'employee'
  order by lower(coalesce(
    nullif(trim(coalesce(u.raw_user_meta_data ->> 'full_name', '')), ''),
    nullif(trim(coalesce(u.raw_user_meta_data ->> 'name', '')), ''),
    split_part(coalesce(u.email, 'Employee'), '@', 1)
  ));
end
$function$;

-- Employees may start/restart work but cannot mark a task completed themselves.
create or replace function public.start_employee_task(p_task_id uuid)
returns public.employee_tasks
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_task public.employee_tasks%rowtype;
begin
  if auth.uid() is null or not exists (
    select 1 from public.staff_roles sr
    where sr.user_id = auth.uid() and sr.role = 'employee'
  ) then
    raise exception 'Only authorized employees can update their work.';
  end if;

  update public.employee_tasks t
  set status = 'in_progress', updated_at = now()
  where t.id = p_task_id
    and t.assigned_to = auth.uid()
    and t.status in ('todo', 'needs_changes')
  returning t.* into v_task;

  if not found then
    raise exception 'This task cannot be started. Refresh the page and check its status.';
  end if;

  return v_task;
end
$function$;

create or replace function public.submit_employee_task(p_task_id uuid)
returns public.employee_tasks
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_task public.employee_tasks%rowtype;
begin
  if auth.uid() is null or not exists (
    select 1 from public.staff_roles sr
    where sr.user_id = auth.uid() and sr.role = 'employee'
  ) then
    raise exception 'Only authorized employees can submit work.';
  end if;

  update public.employee_tasks t
  set status = 'submitted',
      submitted_at = now(),
      reviewed_at = null,
      reviewed_by = null,
      review_note = null,
      updated_at = now()
  where t.id = p_task_id
    and t.assigned_to = auth.uid()
    and t.status = 'in_progress'
  returning t.* into v_task;

  if not found then
    raise exception 'Start the task before submitting it for approval.';
  end if;

  return v_task;
end
$function$;

-- Admins approve submitted work or return it with a note explaining what needs changing.
create or replace function public.review_employee_task(
  p_task_id uuid,
  p_decision text,
  p_review_note text default null
)
returns public.employee_tasks
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_task public.employee_tasks%rowtype;
  v_status text;
  v_note text := nullif(trim(coalesce(p_review_note, '')), '');
begin
  if auth.uid() is null or not exists (
    select 1 from public.staff_roles sr
    where sr.user_id = auth.uid() and sr.role = 'admin'
  ) then
    raise exception 'Only administrators can review submitted work.';
  end if;

  if p_decision is null or p_decision not in ('approve', 'request_changes') then
    raise exception 'Invalid review decision.';
  end if;

  if p_decision = 'request_changes' and v_note is null then
    raise exception 'Add a short note explaining what the employee should change.';
  end if;

  v_status := case when p_decision = 'approve' then 'done' else 'needs_changes' end;

  update public.employee_tasks t
  set status = v_status,
      reviewed_at = now(),
      reviewed_by = auth.uid(),
      review_note = v_note,
      updated_at = now()
  where t.id = p_task_id
    and t.status = 'submitted'
  returning t.* into v_task;

  if not found then
    raise exception 'This task is not waiting for approval. Refresh the page and try again.';
  end if;

  return v_task;
end
$function$;

-- Force all status changes through the role-checked functions above.
revoke update on public.employee_tasks from authenticated;
revoke update (status) on public.employee_tasks from authenticated;

revoke all on function public.list_employee_task_members() from public, anon, authenticated;
revoke all on function public.start_employee_task(uuid) from public, anon, authenticated;
revoke all on function public.submit_employee_task(uuid) from public, anon, authenticated;
revoke all on function public.review_employee_task(uuid, text, text) from public, anon, authenticated;

grant execute on function public.list_employee_task_members() to authenticated;
grant execute on function public.start_employee_task(uuid) to authenticated;
grant execute on function public.submit_employee_task(uuid) to authenticated;
grant execute on function public.review_employee_task(uuid, text, text) to authenticated;

-- 202610150008_validate_task_review_decision

-- A NULL decision must be rejected explicitly; SQL's three-valued logic means
-- "NULL NOT IN (...)" is NULL, not TRUE.
create or replace function public.review_employee_task(
  p_task_id uuid,
  p_decision text,
  p_review_note text default null
)
returns public.employee_tasks
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_task public.employee_tasks%rowtype;
  v_status text;
  v_note text := nullif(trim(coalesce(p_review_note, '')), '');
begin
  if auth.uid() is null or not exists (
    select 1 from public.staff_roles sr
    where sr.user_id = auth.uid() and sr.role = 'admin'
  ) then
    raise exception 'Only administrators can review submitted work.';
  end if;

  if p_decision is null or p_decision not in ('approve', 'request_changes') then
    raise exception 'Invalid review decision.';
  end if;

  if p_decision = 'request_changes' and v_note is null then
    raise exception 'Add a short note explaining what the employee should change.';
  end if;

  v_status := case when p_decision = 'approve' then 'done' else 'needs_changes' end;

  update public.employee_tasks t
  set status = v_status,
      reviewed_at = now(),
      reviewed_by = auth.uid(),
      review_note = v_note,
      updated_at = now()
  where t.id = p_task_id
    and t.status = 'submitted'
  returning t.* into v_task;

  if not found then
    raise exception 'This task is not waiting for approval. Refresh the page and try again.';
  end if;

  return v_task;
end
$function$;

revoke all on function public.review_employee_task(uuid, text, text) from public, anon, authenticated;
grant execute on function public.review_employee_task(uuid, text, text) to authenticated;

-- 202610160001_fix_employee_member_rpc_result

-- Repair the employee list RPC when the existing role column is a PostgreSQL enum
-- or the previously deployed function has a stale OUT-column definition.
-- PostgreSQL cannot change a function's OUT row type with CREATE OR REPLACE.
drop function if exists public.list_employee_task_members();

create function public.list_employee_task_members()
returns table (
  user_id uuid,
  email text,
  display_name text,
  role text,
  created_at timestamptz
)
language plpgsql
security definer
set search_path = ''
as $function$
begin
  if auth.uid() is null or not exists (
    select 1 from public.staff_roles sr
    where sr.user_id = auth.uid() and sr.role::text = 'admin'
  ) then
    raise exception 'Only administrators can list employee accounts.';
  end if;

  return query
  select
    u.id::uuid,
    coalesce(u.email::text, ''),
    coalesce(
      nullif(trim(coalesce(u.raw_user_meta_data ->> 'full_name', '')), ''),
      nullif(trim(coalesce(u.raw_user_meta_data ->> 'name', '')), ''),
      nullif(trim(concat_ws(' ', u.raw_user_meta_data ->> 'given_name', u.raw_user_meta_data ->> 'family_name')), ''),
      split_part(coalesce(u.email::text, 'Employee'), '@', 1)
    )::text,
    sr.role::text,
    sr.created_at::timestamptz
  from public.staff_roles sr
  join auth.users u on u.id = sr.user_id
  where sr.role::text = 'employee'
  order by lower(coalesce(
    nullif(trim(coalesce(u.raw_user_meta_data ->> 'full_name', '')), ''),
    nullif(trim(coalesce(u.raw_user_meta_data ->> 'name', '')), ''),
    split_part(coalesce(u.email::text, 'Employee'), '@', 1)
  ));
end
$function$;

revoke all on function public.list_employee_task_members() from public, anon, authenticated;
grant execute on function public.list_employee_task_members() to authenticated;

-- 202610160002_fix_employee_task_assignment_rls

-- Create tasks through a narrowly scoped, role-checked RPC so task assignment
-- does not depend on fragile client-side INSERT RLS policy comparisons.
create or replace function public.assign_employee_task(
  p_title text,
  p_description text,
  p_assigned_to uuid,
  p_priority text default 'normal',
  p_due_date date default null
)
returns public.employee_tasks
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_task public.employee_tasks%rowtype;
begin
  if auth.uid() is null then
    raise exception 'Sign in before assigning a task.';
  end if;

  if not exists (
    select 1
    from public.staff_roles sr
    where sr.user_id = auth.uid()
      and sr.role::text = 'admin'
  ) then
    raise exception 'Only administrators can assign employee tasks.';
  end if;

  if p_title is null or char_length(trim(p_title)) not between 1 and 160 then
    raise exception 'Task title must contain between 1 and 160 characters.';
  end if;

  if p_priority is null or p_priority not in ('low', 'normal', 'high') then
    raise exception 'Choose a valid task priority.';
  end if;

  if not exists (
    select 1
    from public.staff_roles target
    where target.user_id = p_assigned_to
      and target.role::text = 'employee'
  ) then
    raise exception 'Choose an authorized employee account.';
  end if;

  insert into public.employee_tasks (
    title,
    description,
    assigned_to,
    assigned_by,
    priority,
    due_date
  )
  values (
    trim(p_title),
    nullif(trim(coalesce(p_description, '')), ''),
    p_assigned_to,
    auth.uid(),
    p_priority,
    p_due_date
  )
  returning * into v_task;

  return v_task;
end
$function$;

revoke all on function public.assign_employee_task(text, text, uuid, text, date) from public, anon, authenticated;
grant execute on function public.assign_employee_task(text, text, uuid, text, date) to authenticated;

-- 20261203163000_lock_employee_task_updates_to_workflow_rpcs
-- Task state changes must go through the validated SECURITY DEFINER workflow RPCs.
-- The UI already uses start_employee_task, submit_employee_task and review_employee_task.
revoke update on public.employee_tasks from authenticated;
drop policy if exists "Employees can update their task progress" on public.employee_tasks;
drop policy if exists "Admins can update employee tasks" on public.employee_tasks;

-- 20261203173500_notify_employee_task_workflow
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

revoke all on public.employee_tasks from public,anon,authenticated;
grant select on public.employee_tasks to authenticated;
commit;