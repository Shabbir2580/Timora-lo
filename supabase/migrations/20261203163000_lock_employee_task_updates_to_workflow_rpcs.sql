-- Task state changes must go through the validated SECURITY DEFINER workflow RPCs.
-- The UI already uses start_employee_task, submit_employee_task and review_employee_task.
revoke update on public.employee_tasks from authenticated;
drop policy if exists "Employees can update their task progress" on public.employee_tasks;
drop policy if exists "Admins can update employee tasks" on public.employee_tasks;
