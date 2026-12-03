create or replace function private.touch_support_ticket_on_message()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog
as $$
begin
  update public.support_tickets
  set last_message_at = now(),
      updated_at = now(),
      status = case
        when new.sender_role = 'customer' and status = 'waiting_customer' then 'open'
        else status
      end
  where id = new.ticket_id;
  return new;
end;
$$;

revoke all on function private.touch_support_ticket_on_message() from public, anon, authenticated;
