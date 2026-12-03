-- Internal campaign-visibility predicate. Public ad event recording invokes
-- this as the SECURITY DEFINER owner; clients do not need direct RPC access.
revoke execute on function public.timora_campaign_is_public(uuid) from public, anon, authenticated;