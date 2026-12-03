-- Newsletter signup is a public website action, but the database RPC must not be
-- directly callable from anon/authenticated clients because that bypasses the
-- API route's explicit consent validation.
revoke execute on function public.subscribe_newsletter(text) from public, anon, authenticated;
grant execute on function public.subscribe_newsletter(text) to service_role;