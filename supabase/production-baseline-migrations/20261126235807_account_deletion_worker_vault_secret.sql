do $$
begin
  if not exists (
    select 1 from vault.secrets where name = 'account_deletion_worker_secret'
  ) then
    perform vault.create_secret(
      encode(extensions.gen_random_bytes(32), 'hex'),
      'account_deletion_worker_secret',
      'Shared secret for the account deletion processor and its scheduler'
    );
  end if;
end
$$;

create or replace function public.service_get_account_deletion_worker_secret()
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_secret text;
begin
  select ds.decrypted_secret
    into v_secret
  from vault.decrypted_secrets ds
  where ds.name = 'account_deletion_worker_secret'
  limit 1;

  if v_secret is null or length(v_secret) < 64 then
    raise exception 'account deletion worker secret unavailable';
  end if;

  return v_secret;
end;
$$;

revoke all on function public.service_get_account_deletion_worker_secret() from public, anon, authenticated;
grant execute on function public.service_get_account_deletion_worker_secret() to service_role;
