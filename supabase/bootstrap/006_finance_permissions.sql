begin;
create table if not exists public.staff_permissions (
  user_id uuid primary key references auth.users(id) on delete cascade,
  manage_advertisements boolean not null default false,
  publish_advertisements boolean not null default false,
  manage_advertisers boolean not null default false,
  view_advertisement_analytics boolean not null default false,
  manage_marketing_content boolean not null default false,
  publish_marketing_content boolean not null default false,
  view_sales_analytics boolean not null default false,
  view_profit_analytics boolean not null default false,
  granted_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint publish_ads_requires_manage check (not publish_advertisements or manage_advertisements),
  constraint manage_advertisers_requires_ads check (not manage_advertisers or manage_advertisements),
  constraint publish_marketing_requires_manage check (not publish_marketing_content or manage_marketing_content),
  constraint profit_reports_require_sales check (not view_profit_analytics or view_sales_analytics)
);

alter table public.staff_permissions enable row level security;
drop policy if exists "Staff can read own permissions or admins can read all" on public.staff_permissions;
create policy "Staff can read own permissions or admins can read all"
  on public.staff_permissions for select to authenticated
  using (
    user_id = auth.uid()
    or exists (select 1 from public.staff_roles sr where sr.user_id = auth.uid() and sr.role = 'admin')
  );
drop policy if exists "Admins manage staff permissions" on public.staff_permissions;
create policy "Admins manage staff permissions"
  on public.staff_permissions for all to authenticated
  using (exists (select 1 from public.staff_roles sr where sr.user_id = auth.uid() and sr.role = 'admin'))
  with check (
    exists (select 1 from public.staff_roles sr where sr.user_id = auth.uid() and sr.role = 'admin')
    and exists (select 1 from public.staff_roles target where target.user_id = staff_permissions.user_id and target.role = 'employee')
  );
grant select, insert, update, delete on public.staff_permissions to authenticated;

create table if not exists public.business_expenses (
  id uuid primary key default gen_random_uuid(),
  category text not null check (char_length(trim(category)) between 1 and 100),
  amount_paise bigint not null check (amount_paise > 0),
  incurred_on date not null,
  description text,
  reference_code text,
  recorded_by uuid not null references auth.users(id) on delete restrict,
  created_at timestamptz not null default now()
);
create index if not exists business_expenses_incurred_on_idx on public.business_expenses(incurred_on desc);

create table if not exists public.staff_audit_log (
  id bigint generated always as identity primary key,
  actor_id uuid references auth.users(id) on delete set null,
  action text not null check (char_length(trim(action)) between 1 and 120),
  entity_type text not null check (char_length(trim(entity_type)) between 1 and 80),
  entity_id text,
  details jsonb not null default '{}'::jsonb check (jsonb_typeof(details) = 'object'),
  created_at timestamptz not null default now()
);
create index if not exists staff_audit_log_created_at_idx on public.staff_audit_log(created_at desc);
create index if not exists staff_audit_log_entity_idx on public.staff_audit_log(entity_type, entity_id);

create or replace function public.timora_has_staff_permission(p_permission text)
returns boolean
language sql
stable
security invoker
set search_path = ''
as $function$
  select exists (
    select 1 from public.staff_roles sr
    where sr.user_id = auth.uid() and sr.role = 'admin'
  ) or exists (
    select 1 from public.staff_permissions sp
    where sp.user_id = auth.uid() and exists(select 1 from public.staff_roles sr where sr.user_id=auth.uid() and sr.role='employee')
      and case p_permission
        when 'manage_advertisements' then sp.manage_advertisements
        when 'publish_advertisements' then sp.publish_advertisements
        when 'manage_advertisers' then sp.manage_advertisers
        when 'view_advertisement_analytics' then sp.view_advertisement_analytics
        when 'manage_marketing_content' then sp.manage_marketing_content
        when 'publish_marketing_content' then sp.publish_marketing_content
        when 'view_sales_analytics' then sp.view_sales_analytics
        when 'view_profit_analytics' then sp.view_profit_analytics
        else false
      end
  );
$function$;
revoke all on function public.timora_has_staff_permission(text) from public;
grant execute on function public.timora_has_staff_permission(text) to authenticated;

create or replace function public.manage_staff_permissions(p_user_id uuid, p_permissions jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_before public.staff_permissions%rowtype;
  v_after public.staff_permissions%rowtype;
  v_granted boolean;
begin
  if auth.uid() is null or not exists (
    select 1 from public.staff_roles sr where sr.user_id = auth.uid() and sr.role = 'admin'
  ) then
    raise exception 'admin permission required';
  end if;

  if not exists (
    select 1 from public.staff_roles sr where sr.user_id = p_user_id and sr.role = 'employee'
  ) then
    raise exception 'target must be an existing employee';
  end if;

  select * into v_before from public.staff_permissions where user_id = p_user_id;

  if p_permissions is null then
    delete from public.staff_permissions where user_id = p_user_id;
    insert into public.staff_audit_log(actor_id, action, entity_type, entity_id, details)
    values (auth.uid(), 'staff_permissions_revoked', 'staff_permissions', p_user_id::text,
      jsonb_build_object('previous_permissions', to_jsonb(v_before)));
    return jsonb_build_object('success', true, 'revoked', true);
  end if;

  if jsonb_typeof(p_permissions) <> 'object' then
    raise exception 'permissions must be a JSON object';
  end if;

  if exists (
    select 1 from jsonb_each(p_permissions) e
    where e.key not in (
      'manage_advertisements','publish_advertisements','manage_advertisers',
      'view_advertisement_analytics','manage_marketing_content',
      'publish_marketing_content','view_sales_analytics','view_profit_analytics'
    ) or jsonb_typeof(e.value) <> 'boolean'
  ) then
    raise exception 'unknown permission or non-boolean value';
  end if;

  insert into public.staff_permissions (
    user_id, manage_advertisements, publish_advertisements, manage_advertisers,
    view_advertisement_analytics, manage_marketing_content, publish_marketing_content,
    view_sales_analytics, view_profit_analytics, granted_by, updated_at
  ) values (
    p_user_id,
    coalesce((p_permissions->>'manage_advertisements')::boolean, false),
    coalesce((p_permissions->>'publish_advertisements')::boolean, false),
    coalesce((p_permissions->>'manage_advertisers')::boolean, false),
    coalesce((p_permissions->>'view_advertisement_analytics')::boolean, false),
    coalesce((p_permissions->>'manage_marketing_content')::boolean, false),
    coalesce((p_permissions->>'publish_marketing_content')::boolean, false),
    coalesce((p_permissions->>'view_sales_analytics')::boolean, false),
    coalesce((p_permissions->>'view_profit_analytics')::boolean, false),
    auth.uid(), now()
  )
  on conflict (user_id) do update set
    manage_advertisements = excluded.manage_advertisements,
    publish_advertisements = excluded.publish_advertisements,
    manage_advertisers = excluded.manage_advertisers,
    view_advertisement_analytics = excluded.view_advertisement_analytics,
    manage_marketing_content = excluded.manage_marketing_content,
    publish_marketing_content = excluded.publish_marketing_content,
    view_sales_analytics = excluded.view_sales_analytics,
    view_profit_analytics = excluded.view_profit_analytics,
    granted_by = auth.uid(),
    updated_at = now()
  returning * into v_after;

  insert into public.staff_audit_log(actor_id, action, entity_type, entity_id, details)
  values (
    auth.uid(),
    case when v_before.user_id is null then 'staff_promoted_to_important' else 'staff_permissions_updated' end,
    'staff_permissions',
    p_user_id::text,
    jsonb_build_object('permissions', jsonb_build_object(
      'manage_advertisements', v_after.manage_advertisements,
      'publish_advertisements', v_after.publish_advertisements,
      'manage_advertisers', v_after.manage_advertisers,
      'view_advertisement_analytics', v_after.view_advertisement_analytics,
      'manage_marketing_content', v_after.manage_marketing_content,
      'publish_marketing_content', v_after.publish_marketing_content,
      'view_sales_analytics', v_after.view_sales_analytics,
      'view_profit_analytics', v_after.view_profit_analytics
    ))
  );
  return jsonb_build_object('success', true, 'revoked', false);
end
$function$;
revoke all on function public.manage_staff_permissions(uuid, jsonb) from public;
grant execute on function public.manage_staff_permissions(uuid, jsonb) to authenticated;


-- Reject NULL staff actions explicitly; SQL three-valued logic must not route NULL to removal.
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
    select 1 from public.staff_roles sr
    where sr.user_id = auth.uid() and sr.role = 'admin'
  ) then
    raise exception 'Only admins can manage staff';
  end if;

  v_email := lower(trim(coalesce(p_email, '')));
  if v_email = '' or p_action is null or p_action not in ('add', 'remove') then
    raise exception 'Invalid email or action';
  end if;

  select u.id into v_target_id
  from auth.users u where lower(u.email) = v_email;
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
        return jsonb_build_object('success', true, 'action', 'add', 'email', v_email, 'already_authorized', true);
      end if;
      raise exception 'Staff role could not be updated. Refresh and try again.';
    end if;

    insert into public.staff_audit_log(actor_id, action, entity_type, entity_id, details)
    values (auth.uid(), 'employee_access_granted', 'staff_roles', v_target_id::text,
      jsonb_build_object('email', v_email, 'role', 'employee'));
  else
    delete from public.staff_roles sr
    where sr.user_id = v_target_id and sr.role = 'employee';
    v_changed := found;
    if v_changed then
      insert into public.staff_audit_log(actor_id, action, entity_type, entity_id, details)
      values (auth.uid(), 'employee_access_removed', 'staff_roles', v_target_id::text,
        jsonb_build_object('email', v_email, 'role', 'employee'));
    end if;
  end if;

  return jsonb_build_object('success', true, 'action', p_action, 'email', v_email, 'changed', v_changed);
end;
$function$;
revoke all on function public.manage_staff_role(text, text) from public, anon;
grant execute on function public.manage_staff_role(text, text) to authenticated, service_role;
alter table public.business_expenses enable row level security;
alter table public.staff_audit_log enable row level security;
revoke all on public.staff_permissions,public.business_expenses,public.staff_audit_log from public,anon,authenticated;
grant select on public.staff_permissions,public.business_expenses,public.staff_audit_log to authenticated;
grant insert,update,delete on public.business_expenses to authenticated;
create policy finance_expense_read on public.business_expenses for select to authenticated using(public.timora_has_staff_permission('view_profit_analytics'));
create policy finance_expense_admin_insert on public.business_expenses for insert to authenticated with check(recorded_by=(select auth.uid()) and (select timora_private.is_admin()));
create policy finance_expense_admin_update on public.business_expenses for update to authenticated using((select timora_private.is_admin())) with check((select timora_private.is_admin()));
create policy finance_expense_admin_delete on public.business_expenses for delete to authenticated using((select timora_private.is_admin()));
create policy audit_admin_read on public.staff_audit_log for select to authenticated using((select timora_private.is_admin()));
revoke all on function public.timora_has_staff_permission(text) from public,anon;
alter function public.manage_staff_permissions(uuid,jsonb) set schema private;
revoke all on function private.manage_staff_permissions(uuid,jsonb) from public,anon,authenticated;
grant execute on function private.manage_staff_permissions(uuid,jsonb) to authenticated;
create function public.manage_staff_permissions(p_user_id uuid,p_permissions jsonb default null) returns jsonb language sql security invoker set search_path='' as $$select private.manage_staff_permissions(p_user_id,p_permissions)$$;
revoke all on function public.manage_staff_permissions(uuid,jsonb) from public,anon;
grant execute on function public.manage_staff_permissions(uuid,jsonb) to authenticated;
alter function public.manage_staff_role(text,text) set schema private;
revoke all on function private.manage_staff_role(text,text) from public,anon,authenticated;
grant execute on function private.manage_staff_role(text,text) to authenticated;
create function public.manage_staff_role(p_email text,p_action text) returns jsonb language sql security invoker set search_path='' as $$select private.manage_staff_role(p_email,p_action)$$;
revoke all on function public.manage_staff_role(text,text) from public,anon;
grant execute on function public.manage_staff_role(text,text) to authenticated;
commit;