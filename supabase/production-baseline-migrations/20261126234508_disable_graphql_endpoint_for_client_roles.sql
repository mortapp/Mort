-- GraphQL is unused by the apps (0 requests in 24h). Revoke the entry point so
-- table names are no longer discoverable; REST table privileges are unchanged.
-- Rollback: grant execute on function graphql_public.graphql(text,text,jsonb,jsonb) to anon, authenticated;
revoke execute on function graphql_public.graphql(text,text,jsonb,jsonb) from public, anon, authenticated;
