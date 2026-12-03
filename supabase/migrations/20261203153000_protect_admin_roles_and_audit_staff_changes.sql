-- Prevent employee authorization from demoting an existing administrator.
-- Make staff changes idempotent and record actual changes in the staff audit log.
create or replace function public.manage_staff_role(p_email text, p_action text)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_target_id uuid;
  v_email text;
  v_existing_role text;
  v_changed boolean := false;
begin
  if auth.uid() is null or not exists (
    select 1
    from public.staff_roles sr
    where sr.user_id = auth.uid()
      and sr.role = 'admin'
  ) then
    raise exception 'Only admins can manage staff';
  end if;

  v_email := lower(trim(coalesce(p_email, '')));

  if v_email = '' or p_action not in ('add', 'remove') then
    raise exception 'Invalid email or action';
  end if;

  select u.id
    into v_target_id
  from auth.users u
  where lower(u.email) = v_email;

  if v_target_id is null then
    raise exception 'No registered account found for this email. Ask the person to create a Timora account first.';
  end if;

  if v_target_id = auth.uid() then
    raise exception 'You cannot change your own staff role here';
  end if;

  if p_action = 'add' then
    insert into public.staff_roles (user_id, role)
    values (v_target_id, 'employee')
    on conflict (user_id) do nothing
    returning true into v_changed;

    if not coalesce(v_changed, false) then
      select sr.role into v_existing_role
      from public.staff_roles sr
      where sr.user_id = v_target_id
      for update;

      if v_existing_role = 'admin' then
        raise exception 'This account is already an administrator. Its role was not changed.';
      end if;

      if v_existing_role = 'employee' then
        return jsonb_build_object(
          'success', true,
          'action', 'add',
          'email', v_email,
          'already_authorized', true
        );
      end if;

      raise exception 'Staff role could not be updated. Refresh and try again.';
    end if;

    insert into public.staff_audit_log(actor_id, action, entity_type, entity_id, details)
    values (
      auth.uid(),
      'employee_access_granted',
      'staff_roles',
      v_target_id::text,
      jsonb_build_object('email', v_email, 'role', 'employee')
    );
  else
    delete from public.staff_roles sr
    where sr.user_id = v_target_id
      and sr.role = 'employee';

    v_changed := found;

    if v_changed then
      insert into public.staff_audit_log(actor_id, action, entity_type, entity_id, details)
      values (
        auth.uid(),
        'employee_access_removed',
        'staff_roles',
        v_target_id::text,
        jsonb_build_object('email', v_email, 'role', 'employee')
      );
    end if;
  end if;

  return jsonb_build_object(
    'success', true,
    'action', p_action,
    'email', v_email,
    'changed', v_changed
  );
end;
$function$;

revoke all on function public.manage_staff_role(text, text) from public, anon;
grant execute on function public.manage_staff_role(text, text) to authenticated, service_role;
