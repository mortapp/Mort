-- Guardian-owned Stripe Connect architecture.
-- This migration is PR-only until reviewed and replayed on an isolated Supabase branch.
-- Stripe connected_accounts.user_id is the LEGAL GUARDIAN account owner.
-- Teen marketplace identity is represented by the private mapping below.
-- Payment authorization is separate from the optional Guardian Mode link.

create table private.stripe_guardian_payment_authorizations (
  id uuid primary key default gen_random_uuid(),
  teen_user_id uuid not null references auth.users(id) on delete restrict,
  guardian_user_id uuid not null references auth.users(id) on delete restrict,
  guardian_link_id uuid not null,
  environment text not null check (environment in ('test','live')),
  consent_version text not null check (char_length(consent_version) between 8 and 120),
  teen_consent_text_sha256 text not null check (char_length(teen_consent_text_sha256) = 64 and teen_consent_text_sha256 ~ '^[a-f0-9]{64}'),
  guardian_consent_text_sha256 text check (guardian_consent_text_sha256 is null or (char_length(guardian_consent_text_sha256) = 64 and guardian_consent_text_sha256 ~ '^[a-f0-9]{64}')),
  status text not null default 'teen_requested' check (status in ('teen_requested','active','revoked','review_required')),
  teen_requested_at timestamptz not null default now(),
  guardian_accepted_at timestamptz,
  guardian_accepted_by uuid references auth.users(id) on delete restrict,
  revoked_at timestamptz,
  revoked_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint stripe_guardian_payment_authorization_active_check
    check (status <> 'active' or (guardian_accepted_at is not null and guardian_consent_text_sha256 is not null and revoked_at is null)),
  constraint stripe_guardian_payment_authorization_revoked_check
    check (status <> 'revoked' or revoked_at is not null)
);

do $$
declare
  guardian_link_relation regclass;
begin
  select case
    when link_table.relkind in ('r','p') then 'public.guardian_links'::regclass
    when connection_table.relkind in ('r','p') then 'public.guardian_connections'::regclass
    else null
  end
  into guardian_link_relation
  from (select 1) seed
  left join pg_class link_table
    on link_table.oid = to_regclass('public.guardian_links')
  left join pg_class connection_table
    on connection_table.oid = to_regclass('public.guardian_connections');
  if guardian_link_relation is null then
    raise exception 'guardian_link_base_table_required';
  end if;
  execute format(
    'alter table private.stripe_guardian_payment_authorizations add constraint stripe_guardian_payment_authorizations_guardian_link_fk foreign key (guardian_link_id) references %s(id) on delete RESTRICT',
    guardian_link_relation
  );
end;
$$;


create unique index stripe_guardian_payment_auth_active_teen_env
  on private.stripe_guardian_payment_authorizations(teen_user_id, environment)
  where status = 'active';

create unique index stripe_guardian_payment_auth_pending_version
  on private.stripe_guardian_payment_authorizations(teen_user_id, guardian_user_id, environment, consent_version)
  where status in ('teen_requested','active');

create table private.stripe_guardian_recipient_mappings (
  id uuid primary key default gen_random_uuid(),
  teen_user_id uuid not null references auth.users(id) on delete restrict,
  guardian_user_id uuid not null references auth.users(id) on delete restrict,
  connected_account_id uuid not null references private.stripe_connected_accounts(id) on delete restrict,
  authorization_id uuid not null references private.stripe_guardian_payment_authorizations(id) on delete restrict,
  environment text not null check (environment in ('test','live')),
  status text not null default 'active' check (status in ('active','revoked','review_required')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  revoked_at timestamptz,
  unique (teen_user_id, environment),
  check ((status = 'revoked') = (revoked_at is not null))
);

create index stripe_guardian_recipient_account_idx
  on private.stripe_guardian_recipient_mappings(connected_account_id, environment, status);
create index stripe_guardian_recipient_owner_idx
  on private.stripe_guardian_recipient_mappings(guardian_user_id, environment, status);

alter table private.stripe_guardian_payment_authorizations enable row level security;
alter table private.stripe_guardian_payment_authorizations force row level security;
alter table private.stripe_guardian_recipient_mappings enable row level security;
alter table private.stripe_guardian_recipient_mappings force row level security;

revoke all on private.stripe_guardian_payment_authorizations from public, anon, authenticated;
revoke all on private.stripe_guardian_recipient_mappings from public, anon, authenticated;
grant select, insert, update, delete on private.stripe_guardian_payment_authorizations to service_role;
grant select, insert, update, delete on private.stripe_guardian_recipient_mappings to service_role;

-- A teen must initiate payment-specific setup. An active Guardian Mode link alone
-- is not sufficient authorization to create a Stripe account or receive transfers.
create or replace function public.request_stripe_guardian_payment_setup(
  p_guardian_link_id uuid,
  p_environment text default 'test'
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  teen public.profiles%rowtype;
  link public.guardian_links%rowtype;
  control private.stripe_runtime_controls%rowtype;
  auth_record private.stripe_guardian_payment_authorizations%rowtype;
  v_consent_version constant text := 'mort_guardian_connect_v2_2026-12-05';
begin
  if auth.uid() is null then raise exception 'authentication_required' using errcode = '42501'; end if;
  select * into teen from public.profiles where id = auth.uid();
  if teen.id is null or teen.role <> 'teen' or teen.account_status <> 'active' then
    raise exception 'eligible_teen_required' using errcode = '42501';
  end if;
  if teen.date_of_birth is null
     or date_part('year', age(current_date, teen.date_of_birth)) < 13
     or date_part('year', age(current_date, teen.date_of_birth)) >= 18 then
    raise exception 'teen_age_required' using errcode = '42501';
  end if;
  select * into link from public.guardian_links
   where id = p_guardian_link_id and teen_user_id = auth.uid()
     and status = 'active' and teen_consent_at is not null and guardian_consent_at is not null;
  if link.id is null then raise exception 'active_mutual_guardian_link_required' using errcode = '42501'; end if;

  select * into control from private.stripe_runtime_controls where singleton;
  if p_environment <> private.stripe_environment_for_mode(control.mode) then
    raise exception 'stripe_environment_mismatch';
  end if;
  if not control.stripe_connected_onboarding_enabled or not control.connected_accounts_approved then
    raise exception 'stripe_connected_onboarding_disabled';
  end if;
  if p_environment = 'live' and (not control.stripe_live_mode_enabled or not control.live_owner_approved) then
    raise exception 'stripe_live_disabled';
  end if;
  if p_environment = 'test' and (control.mode <> 'sandbox' or not control.sandbox_provider_qa_approved) then
    raise exception 'sandbox_provider_qa_not_approved';
  end if;

  select * into auth_record from private.stripe_guardian_payment_authorizations authorization
   where teen_user_id = auth.uid()
     and guardian_user_id = link.guardian_user_id
     and environment = p_environment
     and authorization.consent_version = v_consent_version
     and status in ('teen_requested','active')
   order by created_at desc limit 1;
  if auth_record.id is not null then
    return jsonb_build_object('ok', true, 'existing', true,
      'authorization_id', auth_record.id, 'status', auth_record.status,
      'consent_version', auth_record.consent_version);
  end if;

  insert into private.stripe_guardian_payment_authorizations(
    teen_user_id, guardian_user_id, guardian_link_id, environment, consent_version,
    teen_consent_text_sha256, status, teen_requested_at, updated_at
  ) values (
    auth.uid(), link.guardian_user_id, link.id, p_environment, v_consent_version,
    encode(extensions.digest(convert_to(
      'I am asking my linked guardian to set up a Stripe connected account in their own legal name so eligible MORT gig earnings can be transferred to that account. I understand this is separate from optional Guardian Mode, my guardian must review and explicitly accept the payment authorization, and my guardian—not me—will complete Stripe identity and bank verification. I can revoke this payment setup request in MORT.',
      'utf8'
    ), 'sha256'), 'hex'),
    'teen_requested', now(), now()
  )
  returning * into auth_record;

  insert into private.stripe_financial_audit_events(
    actor_id, environment, event_type, subject_type, subject_id, field_names
  ) values (
    auth.uid(), p_environment, 'guardian_payment_setup_requested',
    'guardian_payment_authorization', auth_record.id, array['status','teen_requested_at']
  );
  return jsonb_build_object('ok', true, 'authorization_id', auth_record.id,
    'status', auth_record.status, 'consent_version', auth_record.consent_version);
end;
$$;

create or replace function public.accept_stripe_guardian_payment_setup(
  p_authorization_id uuid,
  p_consent_version text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  auth_record private.stripe_guardian_payment_authorizations%rowtype;
  guardian public.profiles%rowtype;
  teen public.profiles%rowtype;
  link public.guardian_links%rowtype;
begin
  if auth.uid() is null then raise exception 'authentication_required' using errcode = '42501'; end if;
  select * into auth_record from private.stripe_guardian_payment_authorizations
   where id = p_authorization_id for update;
  if auth_record.id is null then raise exception 'payment_authorization_not_found'; end if;
  if auth_record.guardian_user_id <> auth.uid() then
    raise exception 'guardian_authorization_actor_required' using errcode = '42501';
  end if;
  if auth_record.consent_version <> p_consent_version then raise exception 'consent_version_mismatch'; end if;
  if auth_record.status <> 'teen_requested' or auth_record.guardian_accepted_at is not null then
    raise exception 'payment_authorization_not_pending';
  end if;

  select * into guardian from public.profiles where id = auth.uid();
  select * into teen from public.profiles where id = auth_record.teen_user_id;
  if guardian.id is null or guardian.role <> 'guardian' or guardian.account_status <> 'active' then
    raise exception 'active_guardian_required' using errcode = '42501';
  end if;
  if guardian.date_of_birth is null or guardian.date_of_birth > (current_date - interval '18 years')::date then
    raise exception 'verified_adult_guardian_required' using errcode = '42501';
  end if;
  if guardian.verification_status <> 'approved'
     or not exists (
       select 1 from public.verification_cases verification
        where verification.user_id = guardian.id
          and verification.verification_type = 'identity'
          and verification.status = 'verified'
          and (verification.expires_at is null or verification.expires_at > now())
     )
     or not exists (
       select 1 from public.verification_cases verification
        where verification.user_id = guardian.id
          and verification.verification_type = 'age'
          and verification.status = 'verified'
          and (verification.expires_at is null or verification.expires_at > now())
     ) then
    raise exception 'verified_guardian_identity_required' using errcode = '42501';
  end if;
  if teen.id is null or teen.role <> 'teen' or teen.account_status <> 'active'
     or teen.date_of_birth is null
     or date_part('year', age(current_date, teen.date_of_birth)) < 13
     or date_part('year', age(current_date, teen.date_of_birth)) >= 18 then
    raise exception 'eligible_teen_required';
  end if;
  select * into link from public.guardian_links
   where id = auth_record.guardian_link_id
     and teen_user_id = auth_record.teen_user_id
     and guardian_user_id = auth.uid()
     and status = 'active'
     and teen_consent_at is not null
     and guardian_consent_at is not null;
  if link.id is null then raise exception 'active_mutual_guardian_link_required'; end if;

  update private.stripe_guardian_payment_authorizations
     set status = 'active', guardian_accepted_at = now(),
         guardian_accepted_by = auth.uid(),
         guardian_consent_text_sha256 = encode(extensions.digest(convert_to(
           'I confirm I am {teen_name}’s legal guardian and at least 18 years old. I authorize MORT to associate the teen marketplace earnings with a Stripe Express connected account opened in my own legal name. I will provide accurate identity and payout details directly to Stripe and accept the applicable Stripe connected account agreement. I understand Stripe pays out to the bank account attached to my guardian-owned connected account; MORT records the teen marketplace earnings separately, and I am responsible for handling the teen funds in accordance with applicable law. MORT may use this account as the recipient destination for eligible transfers for the teen completed marketplace gigs. This authorization is separate from optional Guardian Mode and may be revoked in MORT, which blocks future transfers but does not reverse transfers already sent.',
           'utf8'), 'sha256'), 'hex'),
         updated_at = now()
   where id = auth_record.id
   returning * into auth_record;
  insert into private.stripe_financial_audit_events(
    actor_id, environment, event_type, subject_type, subject_id, field_names
  ) values (
    auth.uid(), auth_record.environment, 'guardian_payment_setup_accepted',
    'guardian_payment_authorization', auth_record.id,
    array['status','guardian_accepted_at','guardian_accepted_by','consent_version','guardian_consent_text_sha256']
  );
  return jsonb_build_object('ok', true, 'authorization_id', auth_record.id,
    'status', auth_record.status, 'consent_version', auth_record.consent_version);
end;
$$;

create or replace function public.revoke_stripe_guardian_payment_setup(p_authorization_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare auth_record private.stripe_guardian_payment_authorizations%rowtype;
begin
  if auth.uid() is null then raise exception 'authentication_required' using errcode = '42501'; end if;
  select * into auth_record from private.stripe_guardian_payment_authorizations
   where id = p_authorization_id for update;
  if auth_record.id is null then raise exception 'payment_authorization_not_found'; end if;
  if auth.uid() not in (auth_record.teen_user_id, auth_record.guardian_user_id) then
    raise exception 'payment_authorization_party_required' using errcode = '42501';
  end if;
  update private.stripe_guardian_payment_authorizations
     set status = 'revoked', revoked_at = now(), revoked_by = auth.uid(), updated_at = now()
   where id = auth_record.id;
  update private.stripe_guardian_recipient_mappings
     set status = 'revoked', revoked_at = now(), updated_at = now()
   where authorization_id = auth_record.id and status = 'active';
  insert into private.stripe_financial_audit_events(
    actor_id, environment, event_type, subject_type, subject_id, field_names
  ) values (
    auth.uid(), auth_record.environment, 'guardian_payment_setup_revoked',
    'guardian_payment_authorization', auth_record.id, array['status','revoked_at','revoked_by']
  );
  return jsonb_build_object('ok', true, 'status', 'revoked');
end;
$$;

revoke all on function public.request_stripe_guardian_payment_setup(uuid,text) from public, anon;
revoke all on function public.accept_stripe_guardian_payment_setup(uuid,text) from public, anon;
revoke all on function public.revoke_stripe_guardian_payment_setup(uuid) from public, anon;
grant execute on function public.request_stripe_guardian_payment_setup(uuid,text) to authenticated;
grant execute on function public.accept_stripe_guardian_payment_setup(uuid,text) to authenticated;
grant execute on function public.revoke_stripe_guardian_payment_setup(uuid) to authenticated;

-- Service-only preparation. Stripe account owner is the guardian; the teen ID
-- is only a marketplace beneficiary mapping and never a Stripe legal identity.
create or replace function public.stripe_server_prepare_guardian_connected_account(
  p_guardian_user_id uuid, p_teen_user_id uuid, p_environment text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  guardian public.profiles%rowtype;
  teen public.profiles%rowtype;
  link public.guardian_links%rowtype;
  auth_record private.stripe_guardian_payment_authorizations%rowtype;
  account private.stripe_connected_accounts%rowtype;
  control private.stripe_runtime_controls%rowtype;
begin
  perform private.require_stripe_service_role();
  select * into control from private.stripe_runtime_controls where singleton for share;
  if p_environment is distinct from private.stripe_environment_for_mode(control.mode) then
    raise exception 'stripe_environment_mismatch';
  end if;
  if not control.stripe_connected_onboarding_enabled or not control.connected_accounts_approved then
    raise exception 'stripe_connected_onboarding_disabled';
  end if;
  if p_environment = 'live' and (not control.stripe_live_mode_enabled or not control.live_owner_approved) then
    raise exception 'stripe_live_disabled';
  end if;
  if p_environment = 'test' and (
    control.mode <> 'sandbox' or not control.sandbox_provider_qa_approved
    or control.stripe_live_mode_enabled or control.live_owner_approved
  ) then raise exception 'sandbox_provider_qa_not_approved'; end if;

  select * into guardian from public.profiles where id = p_guardian_user_id;
  select * into teen from public.profiles where id = p_teen_user_id;
  if guardian.id is null or guardian.role <> 'guardian' or guardian.account_status <> 'active' then
    raise exception 'active_guardian_required';
  end if;
  if guardian.date_of_birth is null or guardian.date_of_birth > (current_date - interval '18 years')::date then
    raise exception 'verified_adult_guardian_required';
  end if;
  if guardian.verification_status <> 'approved'
     or not exists (
       select 1 from public.verification_cases verification
        where verification.user_id = guardian.id
          and verification.verification_type = 'identity'
          and verification.status = 'verified'
          and (verification.expires_at is null or verification.expires_at > now())
     )
     or not exists (
       select 1 from public.verification_cases verification
        where verification.user_id = guardian.id
          and verification.verification_type = 'age'
          and verification.status = 'verified'
          and (verification.expires_at is null or verification.expires_at > now())
     ) then raise exception 'verified_guardian_identity_required'; end if;
  if teen.id is null or teen.role <> 'teen' or teen.account_status <> 'active' then
    raise exception 'eligible_teen_required';
  end if;
  if teen.date_of_birth is null
     or date_part('year', age(current_date, teen.date_of_birth)) < 13
     or date_part('year', age(current_date, teen.date_of_birth)) >= 18 then
    raise exception 'teen_age_required';
  end if;
  select * into link from public.guardian_links
   where teen_user_id = p_teen_user_id and guardian_user_id = p_guardian_user_id
     and status = 'active' and teen_consent_at is not null and guardian_consent_at is not null;
  if link.id is null then raise exception 'active_mutual_guardian_link_required'; end if;
  select * into auth_record from private.stripe_guardian_payment_authorizations
   where teen_user_id = p_teen_user_id and guardian_user_id = p_guardian_user_id
     and guardian_link_id = link.id and environment = p_environment
     and status = 'active' and teen_requested_at is not null
     and guardian_accepted_at is not null and teen_consent_text_sha256 is not null
     and guardian_consent_text_sha256 is not null and revoked_at is null
   order by guardian_accepted_at desc limit 1;
  if auth_record.id is null then raise exception 'payment_specific_guardian_consent_required'; end if;

  if p_environment = 'test' and not exists (
    select 1 from auth.users guardian_auth
    join auth.users teen_auth on teen_auth.id = p_teen_user_id
    where guardian_auth.id = p_guardian_user_id
      and guardian_auth.email_confirmed_at is not null
      and teen_auth.email_confirmed_at is not null
      and lower(split_part(guardian_auth.email, '@', 2)) = 'qa.mortapp.org'
      and lower(split_part(teen_auth.email, '@', 2)) = 'qa.mortapp.org'
  ) then raise exception 'sandbox_test_account_required'; end if;

  -- Do not share one guardian-owned Stripe account across multiple teen
  -- providers until Stripe has explicitly approved that exact arrangement.
  if exists (
    select 1 from private.stripe_guardian_recipient_mappings mapping
     where mapping.guardian_user_id = p_guardian_user_id
       and mapping.environment = p_environment
       and mapping.teen_user_id <> p_teen_user_id
  ) then raise exception 'guardian_multi_teen_account_mapping_not_approved'; end if;

  select * into account from private.stripe_connected_accounts
   where user_id = p_guardian_user_id and environment = p_environment;
  return jsonb_build_object(
    'ok', true, 'existing', account.id is not null,
    'provider_account_id', account.provider_account_id,
    'connected_account_record_id', account.id,
    'guardian_user_id', p_guardian_user_id,
    'teen_user_id', p_teen_user_id,
    'authorization_id', auth_record.id,
    'environment', p_environment
  );
end;
$$;

create or replace function public.stripe_server_record_guardian_connected_account(
  p_guardian_user_id uuid, p_teen_user_id uuid, p_environment text,
  p_provider_account_id text, p_country text default 'US',
  p_default_currency text default 'USD'
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  prepared jsonb;
  account private.stripe_connected_accounts%rowtype;
  auth_record private.stripe_guardian_payment_authorizations%rowtype;
  mapping private.stripe_guardian_recipient_mappings%rowtype;
begin
  perform private.require_stripe_service_role();
  prepared := public.stripe_server_prepare_guardian_connected_account(
    p_guardian_user_id, p_teen_user_id, p_environment
  );
  if p_provider_account_id is null or p_provider_account_id !~ '^acct_[A-Za-z0-9]+$' then
    raise exception 'provider_account_reference_required';
  end if;
  if prepared->>'existing' = 'true'
     and prepared->>'provider_account_id' is distinct from p_provider_account_id then
    raise exception 'guardian_connected_account_reference_conflict';
  end if;

  insert into private.stripe_connected_accounts(
    user_id, environment, provider_account_id, country, default_currency
  ) values (
    p_guardian_user_id, p_environment, p_provider_account_id,
    upper(p_country), upper(p_default_currency)
  )
  on conflict (user_id, environment) do update
    set updated_at = now()
    where private.stripe_connected_accounts.provider_account_id = excluded.provider_account_id
  returning * into account;
  if account.id is null then raise exception 'guardian_connected_account_reference_conflict'; end if;

  select * into auth_record from private.stripe_guardian_payment_authorizations
   where id = (prepared->>'authorization_id')::uuid and status = 'active' for share;
  if auth_record.id is null then raise exception 'payment_specific_guardian_consent_required'; end if;

  insert into private.stripe_guardian_recipient_mappings(
    teen_user_id, guardian_user_id, connected_account_id, authorization_id, environment, status
  ) values (
    p_teen_user_id, p_guardian_user_id, account.id, auth_record.id, p_environment, 'active'
  )
  on conflict (teen_user_id, environment) do update
    set guardian_user_id = excluded.guardian_user_id,
        connected_account_id = excluded.connected_account_id,
        authorization_id = excluded.authorization_id,
        status = 'active', revoked_at = null, updated_at = now()
    where private.stripe_guardian_recipient_mappings.status = 'revoked'
       or (private.stripe_guardian_recipient_mappings.guardian_user_id = excluded.guardian_user_id
           and private.stripe_guardian_recipient_mappings.connected_account_id = excluded.connected_account_id)
  returning * into mapping;
  if mapping.id is null then raise exception 'active_recipient_mapping_conflict'; end if;

  insert into private.stripe_financial_audit_events(
    actor_id, environment, event_type, subject_type, subject_id, field_names
  ) values (
    p_guardian_user_id, p_environment, 'guardian_owned_connected_account_recorded',
    'connected_account', account.id,
    array['guardian_user_id','teen_user_id','provider_account_id','authorization_id']
  );
  return jsonb_build_object('ok', true, 'connected_account_record_id', account.id,
    'recipient_mapping_id', mapping.id, 'guardian_user_id', p_guardian_user_id,
    'teen_user_id', p_teen_user_id);
end;
$$;

create or replace function public.stripe_server_prepare_connected_account(
  p_user_id uuid, p_environment text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform private.require_stripe_service_role();
  raise exception 'guardian_owned_connect_required';
end;
$$;

revoke all on function public.stripe_server_prepare_guardian_connected_account(uuid,uuid,text)
  from public, anon, authenticated;
revoke all on function public.stripe_server_record_guardian_connected_account(uuid,uuid,text,text,text,text)
  from public, anon, authenticated;
revoke all on function public.stripe_server_prepare_connected_account(uuid,text)
  from public, anon, authenticated;
grant execute on function public.stripe_server_prepare_guardian_connected_account(uuid,uuid,text)
  to service_role;
grant execute on function public.stripe_server_record_guardian_connected_account(uuid,uuid,text,text,text,text)
  to service_role;
grant execute on function public.stripe_server_prepare_connected_account(uuid,text)
  to service_role;

-- A transfer can only resolve to a guardian-owned account through the current
-- payment-specific consent mapping and a still-active mutually-consented link.
create or replace function private.stripe_connected_account_for_teen(
  p_teen_user_id uuid, p_environment text
)
returns private.stripe_connected_accounts
language plpgsql
stable
security definer
set search_path = ''
as $$
declare account private.stripe_connected_accounts%rowtype;
begin
  perform private.require_stripe_service_role();
  select connected.* into account
    from private.stripe_guardian_recipient_mappings mapping
    join private.stripe_connected_accounts connected
      on connected.id = mapping.connected_account_id
     and connected.user_id = mapping.guardian_user_id
     and connected.environment = mapping.environment
    join private.stripe_guardian_payment_authorizations authorization
      on authorization.id = mapping.authorization_id
     and authorization.teen_user_id = mapping.teen_user_id
     and authorization.guardian_user_id = mapping.guardian_user_id
     and authorization.environment = mapping.environment
     and authorization.status = 'active'
     and authorization.guardian_accepted_at is not null
     and authorization.revoked_at is null
    join public.guardian_links link
      on link.id = authorization.guardian_link_id
     and link.teen_user_id = mapping.teen_user_id
     and link.guardian_user_id = mapping.guardian_user_id
     and link.status = 'active'
     and link.teen_consent_at is not null
     and link.guardian_consent_at is not null
    join public.profiles guardian
      on guardian.id = mapping.guardian_user_id
     and guardian.role = 'guardian'
     and guardian.account_status = 'active'
     and guardian.verification_status = 'approved'
     and guardian.date_of_birth <= (current_date - interval '18 years')::date
    join public.profiles teen
      on teen.id = mapping.teen_user_id
     and teen.role = 'teen'
     and teen.account_status = 'active'
     and teen.date_of_birth > (current_date - interval '18 years')::date
     and teen.date_of_birth <= (current_date - interval '13 years')::date
   where mapping.teen_user_id = p_teen_user_id
     and mapping.environment = p_environment
     and mapping.status = 'active'
     and mapping.revoked_at is null
     and exists (
       select 1 from public.verification_cases verification
        where verification.user_id = guardian.id
          and verification.verification_type = 'identity'
          and verification.status = 'verified'
          and (verification.expires_at is null or verification.expires_at > now())
     )
     and exists (
       select 1 from public.verification_cases verification
        where verification.user_id = guardian.id
          and verification.verification_type = 'age'
          and verification.status = 'verified'
          and (verification.expires_at is null or verification.expires_at > now())
     )
   limit 1;
  return account;
end;
$$;
revoke all on function private.stripe_connected_account_for_teen(uuid,text) from public, anon, authenticated;
grant execute on function private.stripe_connected_account_for_teen(uuid,text) to service_role;

-- Settlement and tip transfer preparation now resolve the teen's approved
-- recipient mapping instead of looking for a teen-owned Stripe account.
create or replace function public.stripe_server_prepare_settlement_transfer_v1(
  p_payment_intent_id uuid, p_environment text, p_eligibility_path text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  control private.stripe_runtime_controls%rowtype;
  payment private.stripe_job_payment_intents%rowtype;
  contract public.job_contracts%rowtype;
  settlement private.stripe_job_settlements%rowtype;
  account private.stripe_connected_accounts%rowtype;
  transfer private.stripe_job_transfers%rowtype;
  active_dispute boolean;
  active_nonpayment_dispute boolean;
begin
  perform private.require_stripe_service_role();
  select * into control from private.stripe_runtime_controls where singleton for share;
  if p_environment is distinct from private.stripe_environment_for_mode(control.mode) then
    raise exception 'stripe_environment_mismatch';
  end if;
  if not control.stripe_transfers_enabled or not control.payouts_approved then
    raise exception 'stripe_transfers_disabled';
  end if;
  if p_environment = 'live' and (not control.stripe_live_mode_enabled or not control.live_owner_approved) then
    raise exception 'stripe_live_disabled';
  end if;
  if p_environment = 'test' and (
    control.mode <> 'sandbox' or not control.sandbox_provider_qa_approved
    or control.stripe_live_mode_enabled or control.live_owner_approved
  ) then
    raise exception 'sandbox_provider_qa_not_approved';
  end if;
  if p_eligibility_path not in (
    'mutual_completion_confirmed',
    'completion_confirmed_after_review',
    'completion_without_code_approved',
    'partial_completion_approved',
    'authorized_safety_exit_payment'
  ) then
    raise exception 'invalid_transfer_eligibility_path';
  end if;
  select * into payment from private.stripe_job_payment_intents
   where id = p_payment_intent_id and environment = p_environment for share;
  if payment.id is null then raise exception 'payment_intent_not_found'; end if;
  if payment.normalized_state <> 'SUCCEEDED' then raise exception 'provider_confirmed_funding_required'; end if;
  select * into settlement from private.stripe_job_settlements where payment_intent_id = payment.id;
  if settlement.id is null then raise exception 'finalized_settlement_required'; end if;
  if settlement.compensated_base_cents <= 0 then raise exception 'positive_compensation_required'; end if;

  select * into transfer from private.stripe_job_transfers
   where payment_intent_id = payment.id for update;
  if transfer.id is not null and transfer.provider_transfer_id is not null then
    return jsonb_build_object('ok', true, 'existing', true,
      'transfer_record_id', transfer.id, 'provider_transfer_id', transfer.provider_transfer_id,
      'status', transfer.status);
  end if;

  select * into contract from public.job_contracts
   where id = payment.contract_id for share;
  if contract.id is null or contract.status <> 'completed' then
    raise exception 'completed_contract_required';
  end if;

  select exists(
    select 1 from private.stripe_job_disputes dispute
    where dispute.payment_intent_id = payment.id
      and dispute.status not in ('won', 'closed')
  ) into active_dispute;
  select exists(
    select 1 from public.payment_disputes dispute
    where dispute.contract_id = contract.id
      and dispute.status not in ('resolved', 'closed', 'dismissed')
  ) into active_nonpayment_dispute;
  if active_dispute or active_nonpayment_dispute then
    raise exception 'active_dispute_blocks_transfer';
  end if;
  if exists(
    select 1 from private.stripe_job_refunds refund
    where refund.payment_intent_id = payment.id
      and refund.status = 'succeeded'
  ) then
    raise exception 'refund_blocks_transfer';
  end if;

  account := private.stripe_connected_account_for_teen(payment.teen_id, p_environment);
  if account.id is null or account.onboarding_status <> 'complete'
     or not account.details_submitted or not account.payouts_enabled
     or account.transfers_capability_status <> 'active'
     or account.requirements_status <> 'satisfied'
  then raise exception 'connected_account_not_ready'; end if;

  if transfer.id is not null then
    if transfer.connected_account_id <> account.id then
      raise exception 'recipient_changed_requires_financial_review';
    end if;
    return jsonb_build_object('ok', true, 'existing', true,
      'transfer_record_id', transfer.id, 'provider_transfer_id', transfer.provider_transfer_id,
      'status', transfer.status, 'amount_cents', transfer.amount_cents,
      'currency_code', transfer.currency_code,
      'provider_connected_account_id', account.provider_account_id,
      'provider_source_charge_id', transfer.provider_source_charge_id,
      'transfer_group', payment.transfer_group, 'idempotency_key', transfer.idempotency_key);
  end if;

  insert into private.stripe_job_transfers(
    payment_intent_id, connected_account_id, environment, amount_cents,
    currency_code, provider_source_charge_id, idempotency_key, eligibility_path, status
  ) values (
    payment.id, account.id, p_environment, settlement.compensated_base_cents,
    payment.currency_code, payment.provider_charge_id,
    p_environment || ':settlement-transfer:' || settlement.id::text,
    p_eligibility_path, 'pending'
  ) returning * into transfer;

  return jsonb_build_object('ok', true, 'existing', false,
    'transfer_record_id', transfer.id, 'amount_cents', transfer.amount_cents,
    'currency_code', transfer.currency_code,
    'provider_connected_account_id', account.provider_account_id,
    'provider_source_charge_id', transfer.provider_source_charge_id,
    'transfer_group', payment.transfer_group, 'idempotency_key', transfer.idempotency_key);
end;
$$;

-- Stripe disputes and refunds on post-work tips are separate from job-payment
-- records. Persist them under the tip attempt so the settlement/transfer path
-- can hold funds without misclassifying the tip as a job payment.
create table private.stripe_tip_disputes (
  id uuid primary key default gen_random_uuid(),
  tip_attempt_id uuid not null references private.stripe_tip_attempts(id) on delete restrict,
  environment text not null check (environment in ('test','live')),
  provider_dispute_id text not null check (provider_dispute_id ~ '^dp_[A-Za-z0-9]+$'),
  amount_cents integer not null check (amount_cents > 0),
  currency_code text not null check (currency_code ~ '^[A-Z]{3}$'),
  status text not null check (status in (
    'warning_received','under_review','closed','needs_response','won','lost'
  )),
  reason_code text,
  evidence_due_at timestamptz,
  created_at timestamptz not null default statement_timestamp(),
  updated_at timestamptz not null default statement_timestamp(),
  closed_at timestamptz,
  unique (environment, provider_dispute_id)
);
create index stripe_tip_disputes_attempt_status_idx
  on private.stripe_tip_disputes(tip_attempt_id, status);

create table private.stripe_tip_refunds (
  id uuid primary key default gen_random_uuid(),
  tip_attempt_id uuid not null references private.stripe_tip_attempts(id) on delete restrict,
  environment text not null check (environment in ('test','live')),
  provider_refund_id text not null check (provider_refund_id ~ '^re_[A-Za-z0-9]+$'),
  amount_cents integer not null check (amount_cents > 0),
  currency_code text not null check (currency_code ~ '^[A-Z]{3}$'),
  status text not null check (status in ('pending','succeeded','failed','canceled')),
  failure_reason text,
  created_at timestamptz not null default statement_timestamp(),
  updated_at timestamptz not null default statement_timestamp(),
  closed_at timestamptz,
  unique (environment, provider_refund_id)
);
create index stripe_tip_refunds_attempt_status_idx
  on private.stripe_tip_refunds(tip_attempt_id, status);

alter table private.stripe_tip_disputes enable row level security;
alter table private.stripe_tip_disputes force row level security;
alter table private.stripe_tip_refunds enable row level security;
alter table private.stripe_tip_refunds force row level security;
revoke all on private.stripe_tip_disputes from public, anon, authenticated;
revoke all on private.stripe_tip_refunds from public, anon, authenticated;
grant select, insert, update, delete on private.stripe_tip_disputes to service_role;
grant select, insert, update, delete on private.stripe_tip_refunds to service_role;

alter table private.stripe_tip_transfers
  add column if not exists amount_reversed_cents integer not null default 0;
alter table private.stripe_tip_transfers
  drop constraint if exists stripe_tip_transfers_status_check;
alter table private.stripe_tip_transfers
  add constraint stripe_tip_transfers_status_check
  check (status in ('pending','created','paid','failed','partially_reversed','reversed'));
update private.stripe_tip_transfers
   set amount_reversed_cents = 0
 where amount_reversed_cents is null;
alter table private.stripe_tip_transfers
  alter column amount_reversed_cents set default 0;
alter table private.stripe_tip_transfers
  alter column amount_reversed_cents set not null;
alter table private.stripe_tip_transfers
  drop constraint if exists stripe_tip_transfers_reversed_amount_check;
alter table private.stripe_tip_transfers
  add constraint stripe_tip_transfers_reversed_amount_check
  check (amount_reversed_cents between 0 and amount_cents);

create or replace function public.stripe_server_prepare_tip_transfer_v1(
  p_tip_attempt_id uuid, p_environment text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  control private.stripe_runtime_controls%rowtype;
  tip private.stripe_tip_attempts%rowtype;
  account private.stripe_connected_accounts%rowtype;
  transfer private.stripe_tip_transfers%rowtype;
begin
  perform private.require_stripe_service_role();
  select * into control from private.stripe_runtime_controls where singleton for share;
  if p_environment is distinct from private.stripe_environment_for_mode(control.mode) then
    raise exception 'stripe_environment_mismatch';
  end if;
  if not control.stripe_transfers_enabled or not control.payouts_approved then
    raise exception 'stripe_transfers_disabled';
  end if;
  if p_environment = 'live' and (not control.stripe_live_mode_enabled or not control.live_owner_approved) then
    raise exception 'stripe_live_disabled';
  end if;
  if p_environment = 'test' and (
    control.mode <> 'sandbox' or not control.sandbox_provider_qa_approved
    or control.stripe_live_mode_enabled or control.live_owner_approved
  ) then
    raise exception 'sandbox_provider_qa_not_approved';
  end if;
  select * into tip from private.stripe_tip_attempts
   where id = p_tip_attempt_id and environment = p_environment for share;
  if tip.id is null then raise exception 'tip_attempt_not_found'; end if;
  if tip.normalized_state <> 'SUCCEEDED' then raise exception 'tip_provider_confirmation_required'; end if;
  select * into transfer from private.stripe_tip_transfers
   where tip_attempt_id = tip.id for update;
  if transfer.id is not null and transfer.provider_transfer_id is not null then
    return jsonb_build_object('ok', true, 'existing', true,
      'tip_transfer_id', transfer.id, 'provider_transfer_id', transfer.provider_transfer_id,
      'status', transfer.status);
  end if;

  -- A post-work tip must not be transferred while a provider dispute is open
  -- or a refund is pending/succeeded. Failed/canceled refunds do not block.
  if exists (
    select 1 from private.stripe_tip_disputes dispute
    where dispute.tip_attempt_id = tip.id
      and dispute.status not in ('won', 'closed')
  ) then
    raise exception 'active_tip_dispute_blocks_transfer';
  end if;
  if exists (
    select 1 from private.stripe_tip_refunds refund
    where refund.tip_attempt_id = tip.id
      and refund.status in ('pending', 'succeeded')
  ) then
    raise exception 'tip_refund_blocks_transfer';
  end if;

  account := private.stripe_connected_account_for_teen(tip.worker_id, p_environment);
  if account.id is null or account.onboarding_status <> 'complete'
     or not account.payouts_enabled or account.transfers_capability_status <> 'active'
     or account.requirements_status <> 'satisfied'
  then raise exception 'connected_account_not_ready'; end if;
  if transfer.id is not null then
    if transfer.connected_account_id <> account.id then
      raise exception 'recipient_changed_requires_financial_review';
    end if;
    return jsonb_build_object('ok', true, 'existing', true,
      'tip_transfer_id', transfer.id, 'provider_transfer_id', transfer.provider_transfer_id,
      'status', transfer.status, 'amount_cents', transfer.amount_cents,
      'currency_code', transfer.currency_code,
      'provider_connected_account_id', account.provider_account_id,
      'provider_source_charge_id', null, 'idempotency_key', transfer.idempotency_key);
  end if;
  insert into private.stripe_tip_transfers(
    tip_attempt_id, connected_account_id, environment, amount_cents,
    currency_code, idempotency_key
  ) values (
    tip.id, account.id, p_environment, tip.teen_amount_cents, tip.currency_code,
    p_environment || ':tip-transfer:' || tip.id::text
  ) returning * into transfer;
  return jsonb_build_object('ok', true, 'existing', false,
    'tip_transfer_id', transfer.id, 'amount_cents', transfer.amount_cents,
    'currency_code', transfer.currency_code,
    'provider_connected_account_id', account.provider_account_id,
    'provider_source_charge_id', null, 'idempotency_key', transfer.idempotency_key);
end;
$$;

revoke all on function public.stripe_server_prepare_settlement_transfer_v1(uuid,text,text)
  from public, anon, authenticated;
revoke all on function public.stripe_server_prepare_tip_transfer_v1(uuid,text)
  from public, anon, authenticated;
grant execute on function public.stripe_server_prepare_settlement_transfer_v1(uuid,text,text)
  to service_role;
grant execute on function public.stripe_server_prepare_tip_transfer_v1(uuid,text)
  to service_role;

create or replace function public.stripe_server_prepare_transfer(
  p_contract_id uuid, p_environment text, p_eligibility_path text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  control private.stripe_runtime_controls%rowtype;
  contract public.job_contracts%rowtype;
  payment private.stripe_job_payment_intents%rowtype;
  account private.stripe_connected_accounts%rowtype;
  existing private.stripe_job_transfers%rowtype;
  active_dispute boolean;
  active_nonpayment_dispute boolean;
  idem text;
begin
  perform private.require_stripe_service_role();
  select * into control from private.stripe_runtime_controls where singleton for share;
  if p_environment <> private.stripe_environment_for_mode(control.mode) then raise exception 'stripe_environment_mismatch'; end if;
  if not control.stripe_transfers_enabled or not control.payouts_approved then raise exception 'stripe_transfers_disabled'; end if;
  if p_environment = 'live' and (not control.stripe_live_mode_enabled or not control.live_owner_approved) then raise exception 'stripe_live_disabled'; end if;
  if p_eligibility_path not in ('mutual_completion_confirmed', 'completion_confirmed_after_review', 'completion_without_code_approved', 'partial_completion_approved', 'authorized_safety_exit_payment') then raise exception 'invalid_transfer_eligibility_path'; end if;
  select * into contract from public.job_contracts where id = p_contract_id for share;
  if contract.id is null or contract.status <> 'completed' then raise exception 'completed_contract_required'; end if;
  select * into payment from private.stripe_job_payment_intents
    where contract_id = contract.id and environment = p_environment order by created_at desc limit 1 for update;
  if payment.id is null or payment.status <> 'funded' or payment.provider_charge_id is null then raise exception 'funded_payment_required'; end if;

  account := private.stripe_connected_account_for_teen(contract.teen_id, p_environment);
  if account.id is null or not account.payouts_enabled
     or account.transfers_capability_status <> 'active'
     or account.onboarding_status <> 'complete'
     or account.requirements_status <> 'satisfied'
  then raise exception 'eligible_guardian_connected_account_required'; end if;

  select exists(select 1 from private.stripe_job_disputes dispute
    where dispute.payment_intent_id = payment.id and dispute.status not in ('won', 'closed'))
    into active_dispute;
  select exists(select 1 from public.payment_disputes dispute
    where dispute.contract_id = contract.id and dispute.status not in ('resolved', 'closed', 'dismissed'))
    into active_nonpayment_dispute;
  if active_dispute or active_nonpayment_dispute then raise exception 'active_dispute_blocks_transfer'; end if;
  if exists(select 1 from private.stripe_job_refunds refund
    where refund.payment_intent_id = payment.id and refund.status = 'succeeded')
  then raise exception 'refund_blocks_transfer'; end if;

  select * into existing from private.stripe_job_transfers where payment_intent_id = payment.id;
  idem := p_environment || ':job:' || contract.id::text || ':transfer:1';
  return jsonb_build_object(
    'ok', true, 'existing', existing.id is not null, 'transfer_record_id', existing.id,
    'provider_transfer_id', existing.provider_transfer_id,
    'payment_record_id', payment.id, 'provider_source_charge_id', payment.provider_charge_id,
    'provider_connected_account_id', account.provider_account_id,
    'guardian_user_id', account.user_id, 'teen_user_id', contract.teen_id,
    'amount_cents', payment.earnings_amount_cents, 'currency_code', payment.currency_code,
    'transfer_group', payment.transfer_group, 'idempotency_key', idem,
    'eligibility_path', p_eligibility_path
  );
end;
$$;

revoke all on function public.stripe_server_prepare_transfer(uuid,text,text)
  from public, anon, authenticated;
grant execute on function public.stripe_server_prepare_transfer(uuid,text,text)
  to service_role;

-- Teen-facing status is deliberately read-only and omits guardian KYC/bank data.
create or replace function public.get_my_stripe_recipient_status()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  teen_id uuid := auth.uid();
  v_environment text;
  authorization private.stripe_guardian_payment_authorizations%rowtype;
  mapping private.stripe_guardian_recipient_mappings%rowtype;
  account private.stripe_connected_accounts%rowtype;
begin
  if teen_id is null then raise exception 'authentication_required' using errcode = '42501'; end if;
  if not exists (select 1 from public.profiles where id = teen_id and role = 'teen') then
    raise exception 'teen_account_required' using errcode = '42501';
  end if;
  select private.stripe_environment_for_mode(mode) into v_environment
    from private.stripe_runtime_controls where singleton;
  select * into authorization from private.stripe_guardian_payment_authorizations
   where teen_user_id = teen_id and private.stripe_guardian_payment_authorizations.environment = v_environment
   order by created_at desc limit 1;
  select * into mapping from private.stripe_guardian_recipient_mappings
   where teen_user_id = teen_id and private.stripe_guardian_recipient_mappings.environment = v_environment and status = 'active'
     and revoked_at is null;
  if mapping.id is not null then
    select * into account from private.stripe_connected_accounts
     where id = mapping.connected_account_id and user_id = mapping.guardian_user_id
       and environment = mapping.environment;
  end if;
  return jsonb_build_object(
    'status', case
      when mapping.id is not null and account.id is not null and not exists (
        select 1 from private.stripe_guardian_payment_authorizations payment_auth
        join public.guardian_links link
          on link.id = payment_auth.guardian_link_id
         and link.teen_user_id = payment_auth.teen_user_id
         and link.guardian_user_id = payment_auth.guardian_user_id
         and link.status = 'active'
         and link.teen_consent_at is not null
         and link.guardian_consent_at is not null
        where payment_auth.id = mapping.authorization_id
          and payment_auth.status = 'active'
          and payment_auth.guardian_accepted_at is not null
          and payment_auth.teen_consent_text_sha256 is not null
          and payment_auth.guardian_consent_text_sha256 is not null
          and payment_auth.revoked_at is null
      ) then 'review_required'
      when mapping.id is not null and account.id is not null and not exists (
        select 1 from public.profiles guardian
         where guardian.id = mapping.guardian_user_id
           and guardian.role = 'guardian' and guardian.account_status = 'active'
           and guardian.verification_status = 'approved'
           and guardian.date_of_birth <= (current_date - interval '18 years')::date
           and exists (
             select 1 from public.verification_cases verification
              where verification.user_id = guardian.id
                and verification.verification_type = 'identity'
                and verification.status = 'verified'
                and (verification.expires_at is null or verification.expires_at > now())
           )
           and exists (
             select 1 from public.verification_cases verification
              where verification.user_id = guardian.id
                and verification.verification_type = 'age'
                and verification.status = 'verified'
                and (verification.expires_at is null or verification.expires_at > now())
           )
      ) then 'review_required'
      when mapping.id is not null and account.id is not null then account.onboarding_status
      when authorization.status = 'teen_requested' then 'guardian_consent_pending'
      when authorization.status = 'revoked' then 'revoked'
      when authorization.status = 'review_required' then 'review_required'
      else 'not_started' end,
    'payment_authorization_status', authorization.status,
    'authorization_id', authorization.id,
    'guardian_consent_pending', authorization.status = 'teen_requested',
    'recipient_ready', coalesce(
      account.onboarding_status = 'complete'
      and account.details_submitted
      and account.payouts_enabled
      and account.transfers_capability_status = 'active'
      and account.requirements_status = 'satisfied'
      and exists (
        select 1 from public.profiles guardian
         where guardian.id = mapping.guardian_user_id
           and guardian.role = 'guardian' and guardian.account_status = 'active'
           and guardian.verification_status = 'approved'
           and guardian.date_of_birth <= (current_date - interval '18 years')::date
           and exists (
             select 1 from public.verification_cases verification
              where verification.user_id = guardian.id
                and verification.verification_type = 'identity'
                and verification.status = 'verified'
                and (verification.expires_at is null or verification.expires_at > now())
           )
           and exists (
             select 1 from public.verification_cases verification
              where verification.user_id = guardian.id
                and verification.verification_type = 'age'
                and verification.status = 'verified'
                and (verification.expires_at is null or verification.expires_at > now())
           )
      )
      and exists (
        select 1 from public.profiles teen
         where teen.id = mapping.teen_user_id
           and teen.role = 'teen' and teen.account_status = 'active'
           and teen.date_of_birth > (current_date - interval '18 years')::date
           and teen.date_of_birth <= (current_date - interval '13 years')::date
      )
      and exists (
        select 1 from private.stripe_guardian_payment_authorizations payment_auth
        join public.guardian_links link
          on link.id = payment_auth.guardian_link_id
         and link.teen_user_id = payment_auth.teen_user_id
         and link.guardian_user_id = payment_auth.guardian_user_id
         and link.status = 'active'
         and link.teen_consent_at is not null
         and link.guardian_consent_at is not null
        where payment_auth.id = mapping.authorization_id
          and payment_auth.status = 'active'
          and payment_auth.guardian_accepted_at is not null
          and payment_auth.teen_consent_text_sha256 is not null
          and payment_auth.guardian_consent_text_sha256 is not null
          and payment_auth.revoked_at is null
      ), false
    ),
    'provider', 'stripe'
  );
end;
$$;

create or replace function public.get_my_pending_stripe_guardian_payment_setups()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare guardian_id uuid := auth.uid(); result jsonb;
begin
  if guardian_id is null then raise exception 'authentication_required' using errcode = '42501'; end if;
  if not exists (
    select 1 from public.profiles
     where id = guardian_id and role = 'guardian' and account_status = 'active'
       and verification_status = 'approved'
       and date_of_birth is not null
       and date_of_birth <= (current_date - interval '18 years')::date
  ) or not exists (
    select 1 from public.verification_cases verification
     where verification.user_id = guardian_id
       and verification.verification_type = 'identity'
       and verification.status = 'verified'
       and (verification.expires_at is null or verification.expires_at > now())
  ) or not exists (
    select 1 from public.verification_cases verification
     where verification.user_id = guardian_id
       and verification.verification_type = 'age'
       and verification.status = 'verified'
       and (verification.expires_at is null or verification.expires_at > now())
  ) then raise exception 'verified_adult_guardian_required' using errcode = '42501'; end if;

  select coalesce(jsonb_agg(jsonb_build_object(
    'authorization_id', authorization.id,
    'teen_user_id', teen.id,
    'teen_display_name', coalesce(nullif(btrim(teen.display_name), ''), 'MORT teen'),
    'consent_version', authorization.consent_version,
    'needs_consent', authorization.status = 'teen_requested',
    'recipient_ready', exists (
      select 1
        from private.stripe_guardian_recipient_mappings mapping
        join private.stripe_connected_accounts connected
          on connected.id = mapping.connected_account_id
         and connected.user_id = guardian_id
         and connected.environment = mapping.environment
       where mapping.authorization_id = authorization.id
         and mapping.status = 'active'
         and mapping.revoked_at is null
         and connected.onboarding_status = 'complete'
         and connected.details_submitted
         and connected.payouts_enabled
         and connected.transfers_capability_status = 'active'
         and connected.requirements_status = 'satisfied'
    ),
    'requested_at', authorization.teen_requested_at
  ) order by authorization.teen_requested_at), '[]'::jsonb)
  into result
  from private.stripe_guardian_payment_authorizations authorization
  join public.profiles teen on teen.id = authorization.teen_user_id
  join public.guardian_links link
    on link.id = authorization.guardian_link_id
   and link.teen_user_id = authorization.teen_user_id
   and link.guardian_user_id = guardian_id
   and link.status = 'active'
   and link.teen_consent_at is not null
   and link.guardian_consent_at is not null
  where authorization.guardian_user_id = guardian_id
    and authorization.status in ('teen_requested','active')
    and authorization.revoked_at is null
    and authorization.environment = (
      select private.stripe_environment_for_mode(mode)
      from private.stripe_runtime_controls where singleton
    );
  return jsonb_build_object('ok', true, 'pending', result);
end;
$$;

revoke all on function public.get_my_stripe_recipient_status() from public, anon;
revoke all on function public.get_my_pending_stripe_guardian_payment_setups() from public, anon;
grant execute on function public.get_my_stripe_recipient_status() to authenticated;
grant execute on function public.get_my_pending_stripe_guardian_payment_setups() to authenticated;

create or replace function public.get_my_stripe_guardian_payment_setup_options()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare result jsonb;
begin
  if auth.uid() is null then raise exception 'authentication_required' using errcode = '42501'; end if;
  if not exists (select 1 from public.profiles where id = auth.uid() and role = 'teen' and account_status = 'active') then
    raise exception 'teen_account_required' using errcode = '42501';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object(
    'guardian_link_id', link.id,
    'guardian_user_id', link.guardian_user_id,
    'guardian_display_name', coalesce(nullif(btrim(guardian.display_name), ''), 'Guardian')
  ) order by link.created_at), '[]'::jsonb)
  into result
  from public.guardian_links link
  join public.profiles guardian on guardian.id = link.guardian_user_id
  where link.teen_user_id = auth.uid()
    and link.status = 'active'
    and link.teen_consent_at is not null
    and link.guardian_consent_at is not null
    and guardian.role = 'guardian'
    and guardian.account_status = 'active';
  return jsonb_build_object('ok', true, 'guardians', result);
end;
$$;
revoke all on function public.get_my_stripe_guardian_payment_setup_options() from public, anon;
grant execute on function public.get_my_stripe_guardian_payment_setup_options() to authenticated;


-- Funding quotes must evaluate the currently authorized guardian-owned account.
create or replace function public.stripe_server_create_job_funding_quote_v1(
  p_payer_id uuid,
  p_contract_id uuid,
  p_request_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_now timestamptz := clock_timestamp();
  v_control private.stripe_runtime_controls%rowtype;
  v_environment text;
  v_contract public.job_contracts%rowtype;
  v_job public.jobs%rowtype;
  v_obligation public.job_payment_obligations%rowtype;
  v_payer public.profiles%rowtype;
  v_worker public.profiles%rowtype;
  v_fee_policy private.stripe_financial_policy_versions%rowtype;
  v_fair record;
  v_account private.stripe_connected_accounts%rowtype;
  v_readiness text;
  v_fee integer;
  v_request_hash text;
  v_existing private.stripe_job_funding_quotes%rowtype;
  v_quote private.stripe_job_funding_quotes%rowtype;
  v_quote_id uuid := gen_random_uuid();
  v_superseded_id uuid;
begin
  perform private.require_stripe_service_role();
  if p_payer_id is null or p_contract_id is null or p_request_id is null then
    raise exception 'funding_quote_identifiers_required';
  end if;
  select * into v_control from private.stripe_runtime_controls where singleton for share;
  v_environment := private.stripe_environment_for_mode(v_control.mode);
  if v_environment is null then raise exception 'stripe_mode_disabled'; end if;
  if not v_control.stripe_payments_enabled or not v_control.stripe_job_funding_enabled then
    raise exception 'stripe_job_funding_disabled';
  end if;
  if v_environment = 'live' and (
    not v_control.stripe_live_mode_enabled or not v_control.live_owner_approved
  ) then
    raise exception 'stripe_live_disabled';
  end if;

  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
    v_environment || ':' || p_payer_id::text || ':' || p_contract_id::text, 0
  ));
  v_request_hash := encode(extensions.digest(
    convert_to(jsonb_build_object('contract_id', p_contract_id)::text, 'utf8'), 'sha256'
  ), 'hex');
  select * into v_existing
  from private.stripe_job_funding_quotes
  where environment = v_environment and payer_id = p_payer_id and request_id = p_request_id;
  if v_existing.id is not null then
    if v_existing.request_payload_sha256 <> v_request_hash then
      raise exception 'funding_quote_request_conflict';
    end if;
    return private.job_funding_quote_dto_v1(v_existing) || jsonb_build_object('idempotent', true);
  end if;

  select * into v_contract from public.job_contracts where id = p_contract_id for share;
  if v_contract.id is null or v_contract.adult_id is null or v_contract.adult_id <> p_payer_id then
    raise exception 'adult_contract_party_required' using errcode = '42501';
  end if;
  if v_contract.status <> 'active' or v_contract.active_version_id is null then
    raise exception 'active_contract_required';
  end if;
  select * into v_job from public.jobs where id = v_contract.job_id for share;
  if v_job.id is null or v_job.poster_id <> p_payer_id then
    raise exception 'fundable_job_required';
  end if;
  select * into v_payer from public.profiles where id = v_contract.adult_id;
  select * into v_worker from public.profiles where id = v_contract.teen_id;
  if v_payer.id is null or v_worker.id is null
     or v_payer.role <> 'adult' or v_worker.role <> 'teen'
     or v_payer.account_status <> 'active' or v_worker.account_status <> 'active' then
    raise exception 'eligible_contract_parties_required';
  end if;
  if v_environment = 'test' and (not v_payer.is_test_account or not v_worker.is_test_account) then
    raise exception 'sandbox_test_contract_required';
  end if;
  select * into v_obligation
  from public.job_payment_obligations
  where contract_id = v_contract.id
    and contract_version_id = v_contract.active_version_id
  for share;
  if v_obligation.id is null or v_obligation.amount_cents <= 0
     or v_obligation.obligated_poster_id <> p_payer_id
     or v_obligation.worker_id <> v_contract.teen_id then
    raise exception 'fundable_obligation_required';
  end if;
  if v_obligation.currency_code <> v_control.currency_code then
    raise exception 'funding_quote_currency_mismatch';
  end if;

  select * into v_fee_policy
  from private.resolve_financial_policy_v1(
    v_environment, 'service_fee', v_obligation.currency_code, 'global', v_now
  );
  if v_fee_policy.id is null then raise exception 'service_fee_policy_missing'; end if;
  select * into v_fair
  from private.evaluate_fair_pay_v1(
    v_obligation.amount_cents, v_environment, v_obligation.currency_code,
    v_job.category, v_now
  );
  if not v_fair.may_continue then raise exception 'fair_pay_rejected'; end if;

  v_fee := private.calculate_mort_service_fee_v1(v_obligation.amount_cents, v_fee_policy.id);
  if v_obligation.amount_cents + v_fee > 100000000 then
    raise exception 'payment_amount_limit_exceeded';
  end if;

  v_account := private.stripe_connected_account_for_teen(v_contract.teen_id, v_environment);
  v_readiness := case
    when v_account.id is null then 'NOT_STARTED'
    when v_account.onboarding_status in ('restricted', 'disconnected')
      or v_account.requirements_status = 'restricted' then 'RESTRICTED'
    when v_account.onboarding_status = 'action_required'
      or v_account.requirements_status in ('currently_due', 'past_due') then 'ACTION_REQUIRED'
    when v_account.onboarding_status = 'complete'
      and v_account.details_submitted and v_account.payouts_enabled
      and v_account.transfers_capability_status = 'active'
      and v_account.requirements_status = 'satisfied'
      and v_account.guardian_requirement_status = 'provider_managed_satisfied'
      then 'READY_FOR_TRANSFER'
    else 'PENDING'
  end;

  update private.stripe_job_funding_quotes
  set state = 'EXPIRED', expired_at = v_now
  where environment = v_environment
    and payer_id = p_payer_id
    and contract_version_id = v_contract.active_version_id
    and state = 'ACTIVE'
    and expires_at <= v_now;

  update private.stripe_job_funding_quotes
  set state = 'SUPERSEDED', superseded_at = v_now
  where environment = v_environment
    and payer_id = p_payer_id
    and contract_version_id = v_contract.active_version_id
    and state = 'ACTIVE'
  returning id into v_superseded_id;

  insert into private.stripe_job_funding_quotes (
    id, environment, payer_id, worker_id, job_id, contract_id,
    contract_version_id, obligation_id, base_pay_cents, service_fee_cents,
    authoritative_total_cents, currency_code, financial_policy_version_id,
    fair_pay_policy_version_id, fair_pay_decision, connected_account_id,
    connected_account_readiness, payment_eligibility, provider_availability,
    request_id, request_payload_sha256, state, created_at, expires_at
  ) values (
    v_quote_id, v_environment, p_payer_id, v_contract.teen_id, v_contract.job_id,
    v_contract.id, v_contract.active_version_id, v_obligation.id,
    v_obligation.amount_cents, v_fee, v_obligation.amount_cents + v_fee,
    v_obligation.currency_code, v_fee_policy.id, v_fair.policy_version_id,
    v_fair.decision, v_account.id, v_readiness,
    v_readiness = 'READY_FOR_TRANSFER', 'NOT_CHECKED', p_request_id,
    v_request_hash, 'ACTIVE', v_now,
    v_now + pg_catalog.make_interval(secs => v_fee_policy.quote_ttl_seconds)
  ) returning * into v_quote;

  if v_superseded_id is not null then
    update private.stripe_job_funding_quotes
    set superseded_by_quote_id = v_quote.id
    where id = v_superseded_id;
  end if;
  return private.job_funding_quote_dto_v1(v_quote) || jsonb_build_object('idempotent', false);
end;
$$;

-- Financial operations require an active teen-to-guardian mapping before an
-- execution claim is issued.
create or replace function public.stripe_server_load_resolution_for_execution(
  p_actor_id uuid,
  p_resolution_id uuid,
  p_environment text,
  p_request_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_control private.stripe_runtime_controls%rowtype;
  v_resolution private.stripe_payment_resolutions%rowtype;
  v_payment private.stripe_job_payment_intents%rowtype;
  v_account private.stripe_connected_accounts%rowtype;
begin
  perform private.require_stripe_service_role();
  if not private.has_stripe_financial_role(p_actor_id, array['payment_operations']) then raise exception 'payment_operations_role_required'; end if;
  select * into v_control from private.stripe_runtime_controls where singleton for share;
  if p_environment <> private.stripe_environment_for_mode(v_control.mode) or p_environment <> 'test' then raise exception 'stripe_live_disabled'; end if;
  if not v_control.stripe_transfers_enabled or not v_control.payouts_approved then raise exception 'stripe_transfers_disabled'; end if;
  select * into v_resolution from private.stripe_payment_resolutions where id = p_resolution_id and environment = p_environment for update;
  if v_resolution.id is null then raise exception 'payment_resolution_not_found'; end if;
  if v_resolution.reviewer_id = p_actor_id then raise exception 'reviewer_financial_operator_separation_required'; end if;
  if v_resolution.status = 'completed' then
    return jsonb_build_object('ok', true, 'replayed', true, 'resolution_id', v_resolution.id, 'status', v_resolution.status);
  end if;
  if v_resolution.status not in ('reviewed_pending_financial_execution', 'financial_execution_started', 'provider_processing') then raise exception 'payment_resolution_not_executable'; end if;
  if v_resolution.execution_request_id is not null and v_resolution.execution_request_id <> p_request_id then raise exception 'resolution_execution_already_claimed'; end if;
  if v_resolution.refund_amount_cents > 0 and not v_control.stripe_refunds_enabled then raise exception 'stripe_refunds_disabled'; end if;
  if v_resolution.dispute_id is not null and exists (
    select 1 from public.payment_disputes dispute where dispute.id = v_resolution.dispute_id and dispute.status not in ('resolved_payment_recommended', 'resolved_partial_payment_recommended')
  ) then raise exception 'resolution_changed_or_reopened'; end if;
  select * into v_payment from private.stripe_job_payment_intents where id = v_resolution.payment_intent_id for update;
  if v_payment.status not in ('funded', 'disputed', 'transfer_pending') then raise exception 'payment_state_blocks_resolution'; end if;
  v_account := private.stripe_connected_account_for_teen(v_payment.teen_id, p_environment);
  if v_account.id is not null and (
    v_account.onboarding_status <> 'complete' or not v_account.payouts_enabled
    or v_account.transfers_capability_status <> 'active'
    or v_account.requirements_status <> 'satisfied'
  ) then v_account := null; end if;
  if v_account.id is null then raise exception 'eligible_connected_account_required'; end if;
  update private.stripe_payment_resolutions set
    status = 'financial_execution_started', financial_operator_id = p_actor_id,
    execution_request_id = p_request_id, updated_at = now()
  where id = v_resolution.id returning * into v_resolution;
  insert into private.stripe_financial_audit_events(actor_id, environment, event_type, subject_type, subject_id, safe_reason_code, field_names)
  values (p_actor_id, p_environment, 'resolution_execution_claimed', 'stripe_payment_resolution', v_resolution.id, 'server_resolution_loaded', array['financial_operator_id', 'execution_request_id']);
  return jsonb_build_object(
    'ok', true, 'replayed', false, 'resolution_id', v_resolution.id,
    'transfer_amount_cents', v_resolution.transfer_amount_cents,
    'refund_amount_cents', v_resolution.refund_amount_cents,
    'currency_code', v_resolution.currency_code,
    'provider_connected_account_id', v_account.provider_account_id,
    'provider_source_charge_id', v_payment.provider_charge_id,
    'provider_payment_intent_id', v_payment.provider_payment_intent_id,
    'transfer_idempotency_key', v_resolution.transfer_idempotency_key,
    'refund_idempotency_key', v_resolution.refund_idempotency_key
  );
end;
$$;

-- Provider results must remain reconcilable against the historical destination
-- even if a guardian revokes authorization after a transfer has already started.
create or replace function public.stripe_server_record_resolution_result(
  p_resolution_id uuid,
  p_environment text,
  p_provider_transfer_id text,
  p_provider_refund_id text,
  p_provider_status text,
  p_safe_failure_code text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_resolution private.stripe_payment_resolutions%rowtype;
  v_payment private.stripe_job_payment_intents%rowtype;
  v_account private.stripe_connected_accounts%rowtype;
  v_status text;
begin
  perform private.require_stripe_service_role();
  select * into v_resolution from private.stripe_payment_resolutions where id = p_resolution_id and environment = p_environment for update;
  if v_resolution.id is null then raise exception 'payment_resolution_not_found'; end if;
  if v_resolution.status = 'completed' then return jsonb_build_object('ok', true, 'replayed', true, 'status', v_resolution.status); end if;
  if v_resolution.status not in ('financial_execution_started', 'provider_processing') then raise exception 'resolution_execution_not_claimed'; end if;
  select * into v_payment from private.stripe_job_payment_intents where id = v_resolution.payment_intent_id for update;
  -- Keep historical mapping lookup so a transfer already executed at Stripe
  -- can still be reconciled if guardian authorization was revoked mid-flight.
  select connected.* into v_account
    from private.stripe_guardian_recipient_mappings mapping
    join private.stripe_connected_accounts connected
      on connected.id = mapping.connected_account_id
     and connected.user_id = mapping.guardian_user_id
     and connected.environment = mapping.environment
   where mapping.teen_user_id = v_payment.teen_id
     and mapping.environment = p_environment
   order by mapping.created_at desc
   limit 1;
  if v_resolution.transfer_amount_cents > 0 and p_provider_transfer_id !~ '^tr_[A-Za-z0-9]+$' then raise exception 'provider_transfer_reference_required'; end if;
  if v_resolution.refund_amount_cents > 0 and p_provider_refund_id !~ '^re_[A-Za-z0-9]+$' then raise exception 'provider_refund_reference_required'; end if;
  v_status := case p_provider_status when 'succeeded' then 'completed' when 'processing' then 'provider_processing' else 'failed' end;
  if p_provider_status = 'succeeded' and v_resolution.transfer_amount_cents > 0 then
    if v_account.id is null then raise exception 'guardian_destination_reconciliation_required'; end if;
    insert into private.stripe_job_transfers(
      payment_intent_id, connected_account_id, environment, amount_cents, currency_code,
      provider_transfer_id, provider_source_charge_id, idempotency_key, eligibility_path, status, transferred_at
    ) values (
      v_payment.id, v_account.id, p_environment, v_resolution.transfer_amount_cents, v_resolution.currency_code,
      p_provider_transfer_id, v_payment.provider_charge_id, v_resolution.transfer_idempotency_key,
      v_resolution.eligibility_path, 'paid', now()
    ) on conflict (payment_intent_id) do update set
      provider_transfer_id = coalesce(private.stripe_job_transfers.provider_transfer_id, excluded.provider_transfer_id),
      status = 'paid', transferred_at = coalesce(private.stripe_job_transfers.transferred_at, now()), updated_at = now();
  end if;
  if p_provider_status = 'succeeded' and v_resolution.refund_amount_cents > 0 then
    insert into private.stripe_job_refunds(payment_intent_id, requested_by, environment, amount_cents, provider_refund_id, idempotency_key, reason_code, status)
    values (v_payment.id, v_resolution.financial_operator_id, p_environment, v_resolution.refund_amount_cents, p_provider_refund_id, v_resolution.refund_idempotency_key, 'reviewed_partial_resolution', 'succeeded')
    on conflict (environment, idempotency_key) do update set provider_refund_id = excluded.provider_refund_id, status = 'succeeded', updated_at = now();
  end if;
  update private.stripe_payment_resolutions set
    status = v_status, provider_transfer_id = p_provider_transfer_id,
    provider_refund_id = p_provider_refund_id, safe_failure_code = left(p_safe_failure_code, 120),
    executed_at = case when v_status = 'completed' then now() else executed_at end, updated_at = now()
  where id = v_resolution.id returning * into v_resolution;
  if v_status = 'completed' then
    update private.stripe_job_payment_intents set status = case when v_resolution.refund_amount_cents > 0 then 'partially_refunded' else 'transferred' end, updated_at = now() where id = v_payment.id;
    update public.job_contracts set status = 'completed', closed_at = now() where id = v_resolution.contract_id;
    update public.applications set status = 'completed', updated_at = now() where id = (select application_id from public.job_contracts where id = v_resolution.contract_id);
    update public.jobs set status = 'closed', updated_at = now() where id = (select job_id from public.job_contracts where id = v_resolution.contract_id);
    update public.job_arrival_handshakes set execution_state = 'completed', updated_at = now() where application_id = (select application_id from public.job_contracts where id = v_resolution.contract_id);
    update public.job_payment_obligations set status = 'due', became_due_at = coalesce(became_due_at, now()) where id = v_payment.obligation_id and status in ('pending_release', 'disputed');
    if v_resolution.dispute_id is not null then
      insert into public.payment_dispute_timeline(dispute_id, actor_id, event_type, event_summary)
      values (v_resolution.dispute_id, v_resolution.financial_operator_id, 'provider_resolution_completed', 'The approved server resolution completed through the payment provider.');
    end if;
  end if;
  insert into private.stripe_financial_audit_events(actor_id, environment, event_type, subject_type, subject_id, safe_reason_code, field_names)
  values (v_resolution.financial_operator_id, p_environment, 'resolution_provider_result', 'stripe_payment_resolution', v_resolution.id, v_status, array['status', 'provider_transfer_id', 'provider_refund_id']);
  return jsonb_build_object('ok', true, 'replayed', false, 'resolution_id', v_resolution.id, 'status', v_resolution.status);
end;
$$;

revoke all on function public.stripe_server_create_job_funding_quote_v1(uuid,uuid,uuid)
  from public, anon, authenticated;
grant execute on function public.stripe_server_create_job_funding_quote_v1(uuid,uuid,uuid)
  to service_role;
revoke all on function public.stripe_server_load_resolution_for_execution(uuid,uuid,text,uuid)
  from public, anon, authenticated;
grant execute on function public.stripe_server_load_resolution_for_execution(uuid,uuid,text,uuid)
  to service_role;
revoke all on function public.stripe_server_record_resolution_result(uuid,text,text,text,text,text)
  from public, anon, authenticated;
grant execute on function public.stripe_server_record_resolution_result(uuid,text,text,text,text,text)
  to service_role;
),
  status text not null default 'teen_requested'
    check (status in ('teen_requested','active','revoked','review_required')),
  teen_requested_at timestamptz not null default now(),
  guardian_accepted_at timestamptz,
  guardian_accepted_by uuid references auth.users(id) on delete restrict,
  revoked_at timestamptz,
  revoked_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check ((status = 'active') = (guardian_accepted_at is not null and revoked_at is null)),
  unique (teen_user_id, guardian_user_id, environment, consent_version)
);

create unique index stripe_guardian_payment_auth_active_teen_env
  on private.stripe_guardian_payment_authorizations(teen_user_id, environment)
  where status = 'active';

create table private.stripe_guardian_recipient_mappings (
  id uuid primary key default gen_random_uuid(),
  teen_user_id uuid not null references auth.users(id) on delete restrict,
  guardian_user_id uuid not null references auth.users(id) on delete restrict,
  connected_account_id uuid not null references private.stripe_connected_accounts(id) on delete restrict,
  authorization_id uuid not null references private.stripe_guardian_payment_authorizations(id) on delete restrict,
  environment text not null check (environment in ('test','live')),
  status text not null default 'active' check (status in ('active','revoked','review_required')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  revoked_at timestamptz,
  unique (teen_user_id, environment),
  check ((status = 'revoked') = (revoked_at is not null))
);

create index stripe_guardian_recipient_account_idx
  on private.stripe_guardian_recipient_mappings(connected_account_id, environment, status);
create index stripe_guardian_recipient_owner_idx
  on private.stripe_guardian_recipient_mappings(guardian_user_id, environment, status);

alter table private.stripe_guardian_payment_authorizations enable row level security;
alter table private.stripe_guardian_payment_authorizations force row level security;
alter table private.stripe_guardian_recipient_mappings enable row level security;
alter table private.stripe_guardian_recipient_mappings force row level security;

revoke all on private.stripe_guardian_payment_authorizations from public, anon, authenticated;
revoke all on private.stripe_guardian_recipient_mappings from public, anon, authenticated;
grant select, insert, update, delete on private.stripe_guardian_payment_authorizations to service_role;
grant select, insert, update, delete on private.stripe_guardian_recipient_mappings to service_role;

-- A teen must initiate payment-specific setup. An active Guardian Mode link alone
-- is not sufficient authorization to create a Stripe account or receive transfers.
create or replace function public.stripe_server_record_transfer(
  p_contract_id uuid, p_environment text, p_eligibility_path text,
  p_provider_transfer_id text, p_provider_status text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  control private.stripe_runtime_controls%rowtype;
  contract public.job_contracts%rowtype;
  payment private.stripe_job_payment_intents%rowtype;
  account private.stripe_connected_accounts%rowtype;
  transfer private.stripe_job_transfers%rowtype;
  mapped_status text;
  idempotency text;
begin
  perform private.require_stripe_service_role();
  if p_provider_transfer_id is null or p_provider_transfer_id !~ '^tr_[A-Za-z0-9]+$' then
    raise exception 'provider_transfer_reference_required';
  end if;
  select * into control from private.stripe_runtime_controls where singleton for share;
  if p_environment <> private.stripe_environment_for_mode(control.mode) then
    raise exception 'stripe_environment_mismatch';
  end if;
  if not control.stripe_transfers_enabled or not control.payouts_approved then
    raise exception 'stripe_transfers_disabled';
  end if;
  if p_environment = 'live' and (
    not control.stripe_live_mode_enabled or not control.live_owner_approved
  ) then raise exception 'stripe_live_disabled'; end if;

  select * into contract from public.job_contracts where id = p_contract_id for share;
  if contract.id is null then raise exception 'contract_not_found'; end if;
  select * into payment from private.stripe_job_payment_intents
   where contract_id = contract.id and environment = p_environment
   order by created_at desc limit 1 for update;
  if payment.id is null then raise exception 'payment_intent_not_found'; end if;

  -- Historical mapping is used only to reconcile the exact provider transfer.
  select connected.* into account
    from private.stripe_guardian_recipient_mappings mapping
    join private.stripe_connected_accounts connected
      on connected.id = mapping.connected_account_id
     and connected.user_id = mapping.guardian_user_id
     and connected.environment = mapping.environment
   where mapping.teen_user_id = contract.teen_id
     and mapping.environment = p_environment
   order by mapping.created_at desc
   limit 1;
  if account.id is null then raise exception 'guardian_destination_reconciliation_required'; end if;

  if p_eligibility_path not in ('mutual_completion_confirmed', 'completion_confirmed_after_review', 'completion_without_code_approved', 'partial_completion_approved', 'authorized_safety_exit_payment') then
    raise exception 'invalid_transfer_eligibility_path';
  end if;
  mapped_status := case p_provider_status
    when 'paid' then 'paid'
    when 'failed' then 'failed'
    else 'created'
  end;
  idempotency := p_environment || ':job:' || contract.id::text || ':transfer:1';

  insert into private.stripe_job_transfers(
    payment_intent_id, connected_account_id, environment, amount_cents, currency_code,
    provider_transfer_id, provider_source_charge_id, idempotency_key, eligibility_path,
    status, transferred_at
  ) values (
    payment.id, account.id, p_environment, payment.earnings_amount_cents,
    payment.currency_code, p_provider_transfer_id, payment.provider_charge_id,
    idempotency, p_eligibility_path, mapped_status,
    case when mapped_status in ('created','paid') then now() else null end
  )
  on conflict (payment_intent_id) do update set
    provider_transfer_id = excluded.provider_transfer_id,
    status = excluded.status,
    updated_at = now(),
    transferred_at = coalesce(private.stripe_job_transfers.transferred_at, excluded.transferred_at)
  where private.stripe_job_transfers.provider_transfer_id is null
     or private.stripe_job_transfers.provider_transfer_id = excluded.provider_transfer_id
  returning * into transfer;
  if transfer.id is null then raise exception 'stripe_transfer_reference_conflict'; end if;

  update private.stripe_job_payment_intents
     set status = case when mapped_status = 'failed' then 'transfer_failed' else 'transferred' end,
         updated_at = now()
   where id = payment.id;
  return jsonb_build_object('ok', true, 'transfer_record_id', transfer.id, 'status', transfer.status);
end;
$$;

revoke all on function public.stripe_server_record_transfer(uuid,text,text,text,text)
  from public, anon, authenticated;
grant execute on function public.stripe_server_record_transfer(uuid,text,text,text,text)
  to service_role;
),
  status text not null default 'teen_requested'
    check (status in ('teen_requested','active','revoked','review_required')),
  teen_requested_at timestamptz not null default now(),
  guardian_accepted_at timestamptz,
  guardian_accepted_by uuid references auth.users(id) on delete restrict,
  revoked_at timestamptz,
  revoked_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint stripe_guardian_payment_authorization_active_check
    check (status <> 'active' or (guardian_accepted_at is not null and revoked_at is null)),
  constraint stripe_guardian_payment_authorization_revoked_check
    check (status <> 'revoked' or revoked_at is not null),
  unique (teen_user_id, guardian_user_id, environment, consent_version)
);

create unique index stripe_guardian_payment_auth_active_teen_env
  on private.stripe_guardian_payment_authorizations(teen_user_id, environment)
  where status = 'active';

create table private.stripe_guardian_recipient_mappings (
  id uuid primary key default gen_random_uuid(),
  teen_user_id uuid not null references auth.users(id) on delete restrict,
  guardian_user_id uuid not null references auth.users(id) on delete restrict,
  connected_account_id uuid not null references private.stripe_connected_accounts(id) on delete restrict,
  authorization_id uuid not null references private.stripe_guardian_payment_authorizations(id) on delete restrict,
  environment text not null check (environment in ('test','live')),
  status text not null default 'active' check (status in ('active','revoked','review_required')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  revoked_at timestamptz,
  unique (teen_user_id, environment),
  check ((status = 'revoked') = (revoked_at is not null))
);

create index stripe_guardian_recipient_account_idx
  on private.stripe_guardian_recipient_mappings(connected_account_id, environment, status);
create index stripe_guardian_recipient_owner_idx
  on private.stripe_guardian_recipient_mappings(guardian_user_id, environment, status);

alter table private.stripe_guardian_payment_authorizations enable row level security;
alter table private.stripe_guardian_payment_authorizations force row level security;
alter table private.stripe_guardian_recipient_mappings enable row level security;
alter table private.stripe_guardian_recipient_mappings force row level security;

revoke all on private.stripe_guardian_payment_authorizations from public, anon, authenticated;
revoke all on private.stripe_guardian_recipient_mappings from public, anon, authenticated;
grant select, insert, update, delete on private.stripe_guardian_payment_authorizations to service_role;
grant select, insert, update, delete on private.stripe_guardian_recipient_mappings to service_role;

-- A teen must initiate payment-specific setup. An active Guardian Mode link alone
-- is not sufficient authorization to create a Stripe account or receive transfers.
create or replace function public.request_stripe_guardian_payment_setup(
  p_guardian_link_id uuid,
  p_environment text default 'test'
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  teen public.profiles%rowtype;
  link public.guardian_links%rowtype;
  control private.stripe_runtime_controls%rowtype;
  auth_record private.stripe_guardian_payment_authorizations%rowtype;
  consent_version constant text := 'mort_guardian_connect_v2_2026-12-05';
begin
  if auth.uid() is null then raise exception 'authentication_required' using errcode = '42501'; end if;
  select * into teen from public.profiles where id = auth.uid();
  if teen.id is null or teen.role <> 'teen' or teen.account_status <> 'active' then
    raise exception 'eligible_teen_required' using errcode = '42501';
  end if;
  if teen.date_of_birth is null
     or date_part('year', age(current_date, teen.date_of_birth)) < 13
     or date_part('year', age(current_date, teen.date_of_birth)) >= 18 then
    raise exception 'teen_age_required' using errcode = '42501';
  end if;
  select * into link from public.guardian_links
   where id = p_guardian_link_id and teen_user_id = auth.uid()
     and status = 'active' and teen_consent_at is not null and guardian_consent_at is not null;
  if link.id is null then raise exception 'active_mutual_guardian_link_required' using errcode = '42501'; end if;

  select * into control from private.stripe_runtime_controls where singleton;
  if p_environment <> private.stripe_environment_for_mode(control.mode) then
    raise exception 'stripe_environment_mismatch';
  end if;
  if not control.stripe_connected_onboarding_enabled or not control.connected_accounts_approved then
    raise exception 'stripe_connected_onboarding_disabled';
  end if;
  if p_environment = 'live' and (not control.stripe_live_mode_enabled or not control.live_owner_approved) then
    raise exception 'stripe_live_disabled';
  end if;
  if p_environment = 'test' and (control.mode <> 'sandbox' or not control.sandbox_provider_qa_approved) then
    raise exception 'sandbox_provider_qa_not_approved';
  end if;

  insert into private.stripe_guardian_payment_authorizations(
    teen_user_id, guardian_user_id, guardian_link_id, environment, consent_version,
    consent_text_sha256, status, teen_requested_at, updated_at
  ) values (
    auth.uid(), link.guardian_user_id, link.id, p_environment, consent_version,
    encode(extensions.digest(convert_to(
      'I confirm I am the teen legal guardian and at least 18 years old. I authorize MORT to associate the teen marketplace earnings with a Stripe Express connected account opened in my own legal name. I will provide accurate identity and payout details directly to Stripe and accept the applicable Stripe connected account agreement. I understand Stripe pays out to the bank account attached to my guardian-owned connected account; MORT records the teen marketplace earnings separately, and I am responsible for handling the teen funds in accordance with applicable law. MORT may use this account as the recipient destination for eligible transfers for the teen completed marketplace gigs. This authorization is separate from optional Guardian Mode and may be revoked in MORT, which blocks future transfers but does not reverse transfers already sent.',
      'utf8'
    ), 'sha256'), 'hex'),
    'teen_requested', now(), now()
  )
  on conflict (teen_user_id, guardian_user_id, environment, consent_version)
  do update set status = case
      when private.stripe_guardian_payment_authorizations.status = 'revoked' then 'teen_requested'
      else private.stripe_guardian_payment_authorizations.status end,
    teen_requested_at = case
      when private.stripe_guardian_payment_authorizations.status = 'revoked' then now()
      else private.stripe_guardian_payment_authorizations.teen_requested_at end,
    guardian_accepted_at = case
      when private.stripe_guardian_payment_authorizations.status = 'revoked' then null
      else private.stripe_guardian_payment_authorizations.guardian_accepted_at end,
    guardian_accepted_by = case
      when private.stripe_guardian_payment_authorizations.status = 'revoked' then null
      else private.stripe_guardian_payment_authorizations.guardian_accepted_by end,
    revoked_at = null, revoked_by = null, updated_at = now()
  returning * into auth_record;

  insert into private.stripe_financial_audit_events(
    actor_id, environment, event_type, subject_type, subject_id, field_names
  ) values (
    auth.uid(), p_environment, 'guardian_payment_setup_requested',
    'guardian_payment_authorization', auth_record.id, array['status','teen_requested_at']
  );
  return jsonb_build_object('ok', true, 'authorization_id', auth_record.id,
    'status', auth_record.status, 'consent_version', auth_record.consent_version);
end;
$$;

create or replace function public.accept_stripe_guardian_payment_setup(
  p_authorization_id uuid,
  p_consent_version text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  auth_record private.stripe_guardian_payment_authorizations%rowtype;
  guardian public.profiles%rowtype;
  teen public.profiles%rowtype;
  link public.guardian_links%rowtype;
begin
  if auth.uid() is null then raise exception 'authentication_required' using errcode = '42501'; end if;
  select * into auth_record from private.stripe_guardian_payment_authorizations
   where id = p_authorization_id for update;
  if auth_record.id is null then raise exception 'payment_authorization_not_found'; end if;
  if auth_record.guardian_user_id <> auth.uid() then
    raise exception 'guardian_authorization_actor_required' using errcode = '42501';
  end if;
  if auth_record.consent_version <> p_consent_version then raise exception 'consent_version_mismatch'; end if;
  if auth_record.status <> 'teen_requested' or auth_record.guardian_accepted_at is not null then
    raise exception 'payment_authorization_not_pending';
  end if;

  select * into guardian from public.profiles where id = auth.uid();
  select * into teen from public.profiles where id = auth_record.teen_user_id;
  if guardian.id is null or guardian.role <> 'guardian' or guardian.account_status <> 'active' then
    raise exception 'active_guardian_required' using errcode = '42501';
  end if;
  if guardian.date_of_birth is null or guardian.date_of_birth > (current_date - interval '18 years')::date then
    raise exception 'verified_adult_guardian_required' using errcode = '42501';
  end if;
  if guardian.verification_status <> 'approved'
     or not exists (
       select 1 from public.verification_cases verification
        where verification.user_id = guardian.id
          and verification.verification_type = 'identity'
          and verification.status = 'verified'
          and (verification.expires_at is null or verification.expires_at > now())
     )
     or not exists (
       select 1 from public.verification_cases verification
        where verification.user_id = guardian.id
          and verification.verification_type = 'age'
          and verification.status = 'verified'
          and (verification.expires_at is null or verification.expires_at > now())
     ) then
    raise exception 'verified_guardian_identity_required' using errcode = '42501';
  end if;
  if teen.id is null or teen.role <> 'teen' or teen.account_status <> 'active'
     or teen.date_of_birth is null
     or date_part('year', age(current_date, teen.date_of_birth)) < 13
     or date_part('year', age(current_date, teen.date_of_birth)) >= 18 then
    raise exception 'eligible_teen_required';
  end if;
  select * into link from public.guardian_links
   where id = auth_record.guardian_link_id
     and teen_user_id = auth_record.teen_user_id
     and guardian_user_id = auth.uid()
     and status = 'active'
     and teen_consent_at is not null
     and guardian_consent_at is not null;
  if link.id is null then raise exception 'active_mutual_guardian_link_required'; end if;

  update private.stripe_guardian_payment_authorizations
     set status = 'active', guardian_accepted_at = now(),
         guardian_accepted_by = auth.uid(), updated_at = now()
   where id = auth_record.id
   returning * into auth_record;
  insert into private.stripe_financial_audit_events(
    actor_id, environment, event_type, subject_type, subject_id, field_names
  ) values (
    auth.uid(), auth_record.environment, 'guardian_payment_setup_accepted',
    'guardian_payment_authorization', auth_record.id,
    array['status','guardian_accepted_at','guardian_accepted_by','consent_version','consent_text_sha256']
  );
  return jsonb_build_object('ok', true, 'authorization_id', auth_record.id,
    'status', auth_record.status, 'consent_version', auth_record.consent_version);
end;
$$;

create or replace function public.revoke_stripe_guardian_payment_setup(p_authorization_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare auth_record private.stripe_guardian_payment_authorizations%rowtype;
begin
  if auth.uid() is null then raise exception 'authentication_required' using errcode = '42501'; end if;
  select * into auth_record from private.stripe_guardian_payment_authorizations
   where id = p_authorization_id for update;
  if auth_record.id is null then raise exception 'payment_authorization_not_found'; end if;
  if auth.uid() not in (auth_record.teen_user_id, auth_record.guardian_user_id) then
    raise exception 'payment_authorization_party_required' using errcode = '42501';
  end if;
  update private.stripe_guardian_payment_authorizations
     set status = 'revoked', revoked_at = now(), revoked_by = auth.uid(), updated_at = now()
   where id = auth_record.id;
  update private.stripe_guardian_recipient_mappings
     set status = 'revoked', revoked_at = now(), updated_at = now()
   where authorization_id = auth_record.id and status = 'active';
  insert into private.stripe_financial_audit_events(
    actor_id, environment, event_type, subject_type, subject_id, field_names
  ) values (
    auth.uid(), auth_record.environment, 'guardian_payment_setup_revoked',
    'guardian_payment_authorization', auth_record.id, array['status','revoked_at','revoked_by']
  );
  return jsonb_build_object('ok', true, 'status', 'revoked');
end;
$$;

revoke all on function public.request_stripe_guardian_payment_setup(uuid,text) from public, anon;
revoke all on function public.accept_stripe_guardian_payment_setup(uuid,text) from public, anon;
revoke all on function public.revoke_stripe_guardian_payment_setup(uuid) from public, anon;
grant execute on function public.request_stripe_guardian_payment_setup(uuid,text) to authenticated;
grant execute on function public.accept_stripe_guardian_payment_setup(uuid,text) to authenticated;
grant execute on function public.revoke_stripe_guardian_payment_setup(uuid) to authenticated;

-- Service-only preparation. Stripe account owner is the guardian; the teen ID
-- is only a marketplace beneficiary mapping and never a Stripe legal identity.
create or replace function public.stripe_server_prepare_guardian_connected_account(
  p_guardian_user_id uuid, p_teen_user_id uuid, p_environment text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  guardian public.profiles%rowtype;
  teen public.profiles%rowtype;
  link public.guardian_links%rowtype;
  auth_record private.stripe_guardian_payment_authorizations%rowtype;
  account private.stripe_connected_accounts%rowtype;
  control private.stripe_runtime_controls%rowtype;
begin
  perform private.require_stripe_service_role();
  select * into control from private.stripe_runtime_controls where singleton for share;
  if p_environment is distinct from private.stripe_environment_for_mode(control.mode) then
    raise exception 'stripe_environment_mismatch';
  end if;
  if not control.stripe_connected_onboarding_enabled or not control.connected_accounts_approved then
    raise exception 'stripe_connected_onboarding_disabled';
  end if;
  if p_environment = 'live' and (not control.stripe_live_mode_enabled or not control.live_owner_approved) then
    raise exception 'stripe_live_disabled';
  end if;
  if p_environment = 'test' and (
    control.mode <> 'sandbox' or not control.sandbox_provider_qa_approved
    or control.stripe_live_mode_enabled or control.live_owner_approved
  ) then raise exception 'sandbox_provider_qa_not_approved'; end if;

  select * into guardian from public.profiles where id = p_guardian_user_id;
  select * into teen from public.profiles where id = p_teen_user_id;
  if guardian.id is null or guardian.role <> 'guardian' or guardian.account_status <> 'active' then
    raise exception 'active_guardian_required';
  end if;
  if guardian.date_of_birth is null or guardian.date_of_birth > (current_date - interval '18 years')::date then
    raise exception 'verified_adult_guardian_required';
  end if;
  if guardian.verification_status <> 'approved'
     or not exists (
       select 1 from public.verification_cases verification
        where verification.user_id = guardian.id
          and verification.verification_type = 'identity'
          and verification.status = 'verified'
          and (verification.expires_at is null or verification.expires_at > now())
     )
     or not exists (
       select 1 from public.verification_cases verification
        where verification.user_id = guardian.id
          and verification.verification_type = 'age'
          and verification.status = 'verified'
          and (verification.expires_at is null or verification.expires_at > now())
     ) then raise exception 'verified_guardian_identity_required'; end if;
  if teen.id is null or teen.role <> 'teen' or teen.account_status <> 'active' then
    raise exception 'eligible_teen_required';
  end if;
  if teen.date_of_birth is null
     or date_part('year', age(current_date, teen.date_of_birth)) < 13
     or date_part('year', age(current_date, teen.date_of_birth)) >= 18 then
    raise exception 'teen_age_required';
  end if;
  select * into link from public.guardian_links
   where teen_user_id = p_teen_user_id and guardian_user_id = p_guardian_user_id
     and status = 'active' and teen_consent_at is not null and guardian_consent_at is not null;
  if link.id is null then raise exception 'active_mutual_guardian_link_required'; end if;
  select * into auth_record from private.stripe_guardian_payment_authorizations
   where teen_user_id = p_teen_user_id and guardian_user_id = p_guardian_user_id
     and guardian_link_id = link.id and environment = p_environment
     and status = 'active' and teen_requested_at is not null
     and guardian_accepted_at is not null and revoked_at is null
   order by guardian_accepted_at desc limit 1;
  if auth_record.id is null then raise exception 'payment_specific_guardian_consent_required'; end if;

  if p_environment = 'test' and not exists (
    select 1 from auth.users guardian_auth
    join auth.users teen_auth on teen_auth.id = p_teen_user_id
    where guardian_auth.id = p_guardian_user_id
      and guardian_auth.email_confirmed_at is not null
      and teen_auth.email_confirmed_at is not null
      and lower(split_part(guardian_auth.email, '@', 2)) = 'qa.mortapp.org'
      and lower(split_part(teen_auth.email, '@', 2)) = 'qa.mortapp.org'
  ) then raise exception 'sandbox_test_account_required'; end if;

  -- Do not share one guardian-owned Stripe account across multiple teen
  -- providers until Stripe has explicitly approved that exact arrangement.
  if exists (
    select 1 from private.stripe_guardian_recipient_mappings mapping
     where mapping.guardian_user_id = p_guardian_user_id
       and mapping.environment = p_environment
       and mapping.teen_user_id <> p_teen_user_id
  ) then raise exception 'guardian_multi_teen_account_mapping_not_approved'; end if;

  select * into account from private.stripe_connected_accounts
   where user_id = p_guardian_user_id and environment = p_environment;
  return jsonb_build_object(
    'ok', true, 'existing', account.id is not null,
    'provider_account_id', account.provider_account_id,
    'connected_account_record_id', account.id,
    'guardian_user_id', p_guardian_user_id,
    'teen_user_id', p_teen_user_id,
    'authorization_id', auth_record.id,
    'environment', p_environment
  );
end;
$$;

create or replace function public.stripe_server_record_guardian_connected_account(
  p_guardian_user_id uuid, p_teen_user_id uuid, p_environment text,
  p_provider_account_id text, p_country text default 'US',
  p_default_currency text default 'USD'
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  prepared jsonb;
  account private.stripe_connected_accounts%rowtype;
  auth_record private.stripe_guardian_payment_authorizations%rowtype;
  mapping private.stripe_guardian_recipient_mappings%rowtype;
begin
  perform private.require_stripe_service_role();
  prepared := public.stripe_server_prepare_guardian_connected_account(
    p_guardian_user_id, p_teen_user_id, p_environment
  );
  if p_provider_account_id is null or p_provider_account_id !~ '^acct_[A-Za-z0-9]+$' then
    raise exception 'provider_account_reference_required';
  end if;
  if prepared->>'existing' = 'true'
     and prepared->>'provider_account_id' is distinct from p_provider_account_id then
    raise exception 'guardian_connected_account_reference_conflict';
  end if;

  insert into private.stripe_connected_accounts(
    user_id, environment, provider_account_id, country, default_currency
  ) values (
    p_guardian_user_id, p_environment, p_provider_account_id,
    upper(p_country), upper(p_default_currency)
  )
  on conflict (user_id, environment) do update
    set updated_at = now()
    where private.stripe_connected_accounts.provider_account_id = excluded.provider_account_id
  returning * into account;
  if account.id is null then raise exception 'guardian_connected_account_reference_conflict'; end if;

  select * into auth_record from private.stripe_guardian_payment_authorizations
   where id = (prepared->>'authorization_id')::uuid and status = 'active' for share;
  if auth_record.id is null then raise exception 'payment_specific_guardian_consent_required'; end if;

  insert into private.stripe_guardian_recipient_mappings(
    teen_user_id, guardian_user_id, connected_account_id, authorization_id, environment, status
  ) values (
    p_teen_user_id, p_guardian_user_id, account.id, auth_record.id, p_environment, 'active'
  )
  on conflict (teen_user_id, environment) do update
    set guardian_user_id = excluded.guardian_user_id,
        connected_account_id = excluded.connected_account_id,
        authorization_id = excluded.authorization_id,
        status = 'active', revoked_at = null, updated_at = now()
    where private.stripe_guardian_recipient_mappings.status = 'revoked'
       or (private.stripe_guardian_recipient_mappings.guardian_user_id = excluded.guardian_user_id
           and private.stripe_guardian_recipient_mappings.connected_account_id = excluded.connected_account_id)
  returning * into mapping;
  if mapping.id is null then raise exception 'active_recipient_mapping_conflict'; end if;

  insert into private.stripe_financial_audit_events(
    actor_id, environment, event_type, subject_type, subject_id, field_names
  ) values (
    p_guardian_user_id, p_environment, 'guardian_owned_connected_account_recorded',
    'connected_account', account.id,
    array['guardian_user_id','teen_user_id','provider_account_id','authorization_id']
  );
  return jsonb_build_object('ok', true, 'connected_account_record_id', account.id,
    'recipient_mapping_id', mapping.id, 'guardian_user_id', p_guardian_user_id,
    'teen_user_id', p_teen_user_id);
end;
$$;

create or replace function public.stripe_server_prepare_connected_account(
  p_user_id uuid, p_environment text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform private.require_stripe_service_role();
  raise exception 'guardian_owned_connect_required';
end;
$$;

revoke all on function public.stripe_server_prepare_guardian_connected_account(uuid,uuid,text)
  from public, anon, authenticated;
revoke all on function public.stripe_server_record_guardian_connected_account(uuid,uuid,text,text,text,text)
  from public, anon, authenticated;
revoke all on function public.stripe_server_prepare_connected_account(uuid,text)
  from public, anon, authenticated;
grant execute on function public.stripe_server_prepare_guardian_connected_account(uuid,uuid,text)
  to service_role;
grant execute on function public.stripe_server_record_guardian_connected_account(uuid,uuid,text,text,text,text)
  to service_role;
grant execute on function public.stripe_server_prepare_connected_account(uuid,text)
  to service_role;

-- A transfer can only resolve to a guardian-owned account through the current
-- payment-specific consent mapping and a still-active mutually-consented link.
create or replace function private.stripe_connected_account_for_teen(
  p_teen_user_id uuid, p_environment text
)
returns private.stripe_connected_accounts
language plpgsql
stable
security definer
set search_path = ''
as $$
declare account private.stripe_connected_accounts%rowtype;
begin
  perform private.require_stripe_service_role();
  select connected.* into account
    from private.stripe_guardian_recipient_mappings mapping
    join private.stripe_connected_accounts connected
      on connected.id = mapping.connected_account_id
     and connected.user_id = mapping.guardian_user_id
     and connected.environment = mapping.environment
    join private.stripe_guardian_payment_authorizations authorization
      on authorization.id = mapping.authorization_id
     and authorization.teen_user_id = mapping.teen_user_id
     and authorization.guardian_user_id = mapping.guardian_user_id
     and authorization.environment = mapping.environment
     and authorization.status = 'active'
     and authorization.guardian_accepted_at is not null
     and authorization.revoked_at is null
    join public.guardian_links link
      on link.id = authorization.guardian_link_id
     and link.teen_user_id = mapping.teen_user_id
     and link.guardian_user_id = mapping.guardian_user_id
     and link.status = 'active'
     and link.teen_consent_at is not null
     and link.guardian_consent_at is not null
    join public.profiles guardian
      on guardian.id = mapping.guardian_user_id
     and guardian.role = 'guardian'
     and guardian.account_status = 'active'
     and guardian.verification_status = 'approved'
     and guardian.date_of_birth <= (current_date - interval '18 years')::date
    join public.profiles teen
      on teen.id = mapping.teen_user_id
     and teen.role = 'teen'
     and teen.account_status = 'active'
     and teen.date_of_birth > (current_date - interval '18 years')::date
     and teen.date_of_birth <= (current_date - interval '13 years')::date
   where mapping.teen_user_id = p_teen_user_id
     and mapping.environment = p_environment
     and mapping.status = 'active'
     and mapping.revoked_at is null
     and exists (
       select 1 from public.verification_cases verification
        where verification.user_id = guardian.id
          and verification.verification_type = 'identity'
          and verification.status = 'verified'
          and (verification.expires_at is null or verification.expires_at > now())
     )
     and exists (
       select 1 from public.verification_cases verification
        where verification.user_id = guardian.id
          and verification.verification_type = 'age'
          and verification.status = 'verified'
          and (verification.expires_at is null or verification.expires_at > now())
     )
   limit 1;
  return account;
end;
$$;
revoke all on function private.stripe_connected_account_for_teen(uuid,text) from public, anon, authenticated;
grant execute on function private.stripe_connected_account_for_teen(uuid,text) to service_role;

-- Settlement and tip transfer preparation now resolve the teen's approved
-- recipient mapping instead of looking for a teen-owned Stripe account.
create or replace function public.stripe_server_prepare_settlement_transfer_v1(
  p_payment_intent_id uuid, p_environment text, p_eligibility_path text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  payment private.stripe_job_payment_intents%rowtype;
  settlement private.stripe_job_settlements%rowtype;
  account private.stripe_connected_accounts%rowtype;
  transfer private.stripe_job_transfers%rowtype;
begin
  perform private.require_stripe_service_role();
  select * into payment from private.stripe_job_payment_intents
   where id = p_payment_intent_id and environment = p_environment for share;
  if payment.id is null then raise exception 'payment_intent_not_found'; end if;
  if payment.normalized_state <> 'SUCCEEDED' then raise exception 'provider_confirmed_funding_required'; end if;
  select * into settlement from private.stripe_job_settlements where payment_intent_id = payment.id;
  if settlement.id is null then raise exception 'finalized_settlement_required'; end if;
  if settlement.compensated_base_cents <= 0 then raise exception 'positive_compensation_required'; end if;

  account := private.stripe_connected_account_for_teen(payment.teen_id, p_environment);
  if account.id is null or account.onboarding_status <> 'complete'
     or not account.details_submitted or not account.payouts_enabled
     or account.transfers_capability_status <> 'active'
     or account.requirements_status <> 'satisfied'
  then raise exception 'connected_account_not_ready'; end if;

  select * into transfer from private.stripe_job_transfers
   where payment_intent_id = payment.id for update;
  if transfer.id is not null then
    return jsonb_build_object('ok', true, 'existing', true,
      'transfer_record_id', transfer.id, 'provider_transfer_id', transfer.provider_transfer_id,
      'status', transfer.status, 'amount_cents', transfer.amount_cents,
      'currency_code', transfer.currency_code,
      'provider_connected_account_id', account.provider_account_id,
      'provider_source_charge_id', transfer.provider_source_charge_id,
      'transfer_group', payment.transfer_group, 'idempotency_key', transfer.idempotency_key);
  end if;

  insert into private.stripe_job_transfers(
    payment_intent_id, connected_account_id, environment, amount_cents,
    currency_code, provider_source_charge_id, idempotency_key, eligibility_path, status
  ) values (
    payment.id, account.id, p_environment, settlement.compensated_base_cents,
    payment.currency_code, payment.provider_charge_id,
    p_environment || ':settlement-transfer:' || settlement.id::text,
    p_eligibility_path, 'pending'
  ) returning * into transfer;

  return jsonb_build_object('ok', true, 'existing', false,
    'transfer_record_id', transfer.id, 'amount_cents', transfer.amount_cents,
    'currency_code', transfer.currency_code,
    'provider_connected_account_id', account.provider_account_id,
    'provider_source_charge_id', transfer.provider_source_charge_id,
    'transfer_group', payment.transfer_group, 'idempotency_key', transfer.idempotency_key);
end;
$$;

create or replace function public.stripe_server_prepare_tip_transfer_v1(
  p_tip_attempt_id uuid, p_environment text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  tip private.stripe_tip_attempts%rowtype;
  account private.stripe_connected_accounts%rowtype;
  transfer private.stripe_tip_transfers%rowtype;
begin
  perform private.require_stripe_service_role();
  select * into tip from private.stripe_tip_attempts
   where id = p_tip_attempt_id and environment = p_environment for share;
  if tip.id is null then raise exception 'tip_attempt_not_found'; end if;
  if tip.normalized_state <> 'SUCCEEDED' then raise exception 'tip_provider_confirmation_required'; end if;
  account := private.stripe_connected_account_for_teen(tip.worker_id, p_environment);
  if account.id is null or account.onboarding_status <> 'complete'
     or not account.payouts_enabled or account.transfers_capability_status <> 'active'
     or account.requirements_status <> 'satisfied'
  then raise exception 'connected_account_not_ready'; end if;
  select * into transfer from private.stripe_tip_transfers
   where tip_attempt_id = tip.id for update;
  if transfer.id is not null then
    return jsonb_build_object('ok', true, 'existing', true,
      'tip_transfer_id', transfer.id, 'provider_transfer_id', transfer.provider_transfer_id,
      'status', transfer.status);
  end if;
  insert into private.stripe_tip_transfers(
    tip_attempt_id, connected_account_id, environment, amount_cents,
    currency_code, idempotency_key
  ) values (
    tip.id, account.id, p_environment, tip.teen_amount_cents, tip.currency_code,
    p_environment || ':tip-transfer:' || tip.id::text
  ) returning * into transfer;
  return jsonb_build_object('ok', true, 'existing', false,
    'tip_transfer_id', transfer.id, 'amount_cents', transfer.amount_cents,
    'currency_code', transfer.currency_code,
    'provider_connected_account_id', account.provider_account_id,
    'provider_source_charge_id', null, 'idempotency_key', transfer.idempotency_key);
end;
$$;

revoke all on function public.stripe_server_prepare_settlement_transfer_v1(uuid,text,text)
  from public, anon, authenticated;
revoke all on function public.stripe_server_prepare_tip_transfer_v1(uuid,text)
  from public, anon, authenticated;
grant execute on function public.stripe_server_prepare_settlement_transfer_v1(uuid,text,text)
  to service_role;
grant execute on function public.stripe_server_prepare_tip_transfer_v1(uuid,text)
  to service_role;

create or replace function public.stripe_server_prepare_transfer(
  p_contract_id uuid, p_environment text, p_eligibility_path text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  control private.stripe_runtime_controls%rowtype;
  contract public.job_contracts%rowtype;
  payment private.stripe_job_payment_intents%rowtype;
  account private.stripe_connected_accounts%rowtype;
  existing private.stripe_job_transfers%rowtype;
  active_dispute boolean;
  active_nonpayment_dispute boolean;
  idem text;
begin
  perform private.require_stripe_service_role();
  select * into control from private.stripe_runtime_controls where singleton for share;
  if p_environment <> private.stripe_environment_for_mode(control.mode) then raise exception 'stripe_environment_mismatch'; end if;
  if not control.stripe_transfers_enabled or not control.payouts_approved then raise exception 'stripe_transfers_disabled'; end if;
  if p_environment = 'live' and (not control.stripe_live_mode_enabled or not control.live_owner_approved) then raise exception 'stripe_live_disabled'; end if;
  if p_eligibility_path not in ('mutual_completion_confirmed', 'completion_confirmed_after_review', 'completion_without_code_approved', 'partial_completion_approved', 'authorized_safety_exit_payment') then raise exception 'invalid_transfer_eligibility_path'; end if;
  select * into contract from public.job_contracts where id = p_contract_id for share;
  if contract.id is null or contract.status <> 'completed' then raise exception 'completed_contract_required'; end if;
  select * into payment from private.stripe_job_payment_intents
    where contract_id = contract.id and environment = p_environment order by created_at desc limit 1 for update;
  if payment.id is null or payment.status <> 'funded' or payment.provider_charge_id is null then raise exception 'funded_payment_required'; end if;

  account := private.stripe_connected_account_for_teen(contract.teen_id, p_environment);
  if account.id is null or not account.payouts_enabled
     or account.transfers_capability_status <> 'active'
     or account.onboarding_status <> 'complete'
     or account.requirements_status <> 'satisfied'
  then raise exception 'eligible_guardian_connected_account_required'; end if;

  select exists(select 1 from private.stripe_job_disputes dispute
    where dispute.payment_intent_id = payment.id and dispute.status not in ('won', 'closed'))
    into active_dispute;
  select exists(select 1 from public.payment_disputes dispute
    where dispute.contract_id = contract.id and dispute.status not in ('resolved', 'closed', 'dismissed'))
    into active_nonpayment_dispute;
  if active_dispute or active_nonpayment_dispute then raise exception 'active_dispute_blocks_transfer'; end if;
  if exists(select 1 from private.stripe_job_refunds refund
    where refund.payment_intent_id = payment.id and refund.status = 'succeeded')
  then raise exception 'refund_blocks_transfer'; end if;

  select * into existing from private.stripe_job_transfers where payment_intent_id = payment.id;
  idem := p_environment || ':job:' || contract.id::text || ':transfer:1';
  return jsonb_build_object(
    'ok', true, 'existing', existing.id is not null, 'transfer_record_id', existing.id,
    'provider_transfer_id', existing.provider_transfer_id,
    'payment_record_id', payment.id, 'provider_source_charge_id', payment.provider_charge_id,
    'provider_connected_account_id', account.provider_account_id,
    'guardian_user_id', account.user_id, 'teen_user_id', contract.teen_id,
    'amount_cents', payment.earnings_amount_cents, 'currency_code', payment.currency_code,
    'transfer_group', payment.transfer_group, 'idempotency_key', idem,
    'eligibility_path', p_eligibility_path
  );
end;
$$;

revoke all on function public.stripe_server_prepare_transfer(uuid,text,text)
  from public, anon, authenticated;
grant execute on function public.stripe_server_prepare_transfer(uuid,text,text)
  to service_role;

-- Teen-facing status is deliberately read-only and omits guardian KYC/bank data.
create or replace function public.get_my_stripe_recipient_status()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  teen_id uuid := auth.uid();
  v_environment text;
  authorization private.stripe_guardian_payment_authorizations%rowtype;
  mapping private.stripe_guardian_recipient_mappings%rowtype;
  account private.stripe_connected_accounts%rowtype;
begin
  if teen_id is null then raise exception 'authentication_required' using errcode = '42501'; end if;
  if not exists (select 1 from public.profiles where id = teen_id and role = 'teen') then
    raise exception 'teen_account_required' using errcode = '42501';
  end if;
  select private.stripe_environment_for_mode(mode) into v_environment
    from private.stripe_runtime_controls where singleton;
  select * into authorization from private.stripe_guardian_payment_authorizations
   where teen_user_id = teen_id and private.stripe_guardian_payment_authorizations.environment = v_environment
   order by created_at desc limit 1;
  select * into mapping from private.stripe_guardian_recipient_mappings
   where teen_user_id = teen_id and private.stripe_guardian_recipient_mappings.environment = v_environment and status = 'active'
     and revoked_at is null;
  if mapping.id is not null then
    select * into account from private.stripe_connected_accounts
     where id = mapping.connected_account_id and user_id = mapping.guardian_user_id
       and environment = mapping.environment;
  end if;
  return jsonb_build_object(
    'status', case
      when mapping.id is not null and account.id is not null and not exists (
        select 1 from public.profiles guardian
         where guardian.id = mapping.guardian_user_id
           and guardian.role = 'guardian' and guardian.account_status = 'active'
           and guardian.verification_status = 'approved'
           and guardian.date_of_birth <= (current_date - interval '18 years')::date
           and exists (
             select 1 from public.verification_cases verification
              where verification.user_id = guardian.id
                and verification.verification_type = 'identity'
                and verification.status = 'verified'
                and (verification.expires_at is null or verification.expires_at > now())
           )
           and exists (
             select 1 from public.verification_cases verification
              where verification.user_id = guardian.id
                and verification.verification_type = 'age'
                and verification.status = 'verified'
                and (verification.expires_at is null or verification.expires_at > now())
           )
      ) then 'review_required'
      when mapping.id is not null and account.id is not null then account.onboarding_status
      when authorization.status = 'teen_requested' then 'guardian_consent_pending'
      when authorization.status = 'revoked' then 'revoked'
      when authorization.status = 'review_required' then 'review_required'
      else 'not_started' end,
    'payment_authorization_status', authorization.status,
    'guardian_consent_pending', authorization.status = 'teen_requested',
    'recipient_ready', coalesce(
      account.onboarding_status = 'complete'
      and account.details_submitted
      and account.payouts_enabled
      and account.transfers_capability_status = 'active'
      and account.requirements_status = 'satisfied'
      and exists (
        select 1 from public.profiles guardian
         where guardian.id = mapping.guardian_user_id
           and guardian.role = 'guardian' and guardian.account_status = 'active'
           and guardian.verification_status = 'approved'
           and guardian.date_of_birth <= (current_date - interval '18 years')::date
           and exists (
             select 1 from public.verification_cases verification
              where verification.user_id = guardian.id
                and verification.verification_type = 'identity'
                and verification.status = 'verified'
                and (verification.expires_at is null or verification.expires_at > now())
           )
           and exists (
             select 1 from public.verification_cases verification
              where verification.user_id = guardian.id
                and verification.verification_type = 'age'
                and verification.status = 'verified'
                and (verification.expires_at is null or verification.expires_at > now())
           )
      )
      and exists (
        select 1 from public.profiles teen
         where teen.id = mapping.teen_user_id
           and teen.role = 'teen' and teen.account_status = 'active'
           and teen.date_of_birth > (current_date - interval '18 years')::date
           and teen.date_of_birth <= (current_date - interval '13 years')::date
      ), false
    ),
    'provider', 'stripe'
  );
end;
$$;

create or replace function public.get_my_pending_stripe_guardian_payment_setups()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare guardian_id uuid := auth.uid(); result jsonb;
begin
  if guardian_id is null then raise exception 'authentication_required' using errcode = '42501'; end if;
  if not exists (
    select 1 from public.profiles
     where id = guardian_id and role = 'guardian' and account_status = 'active'
       and verification_status = 'approved'
       and date_of_birth is not null
       and date_of_birth <= (current_date - interval '18 years')::date
  ) or not exists (
    select 1 from public.verification_cases verification
     where verification.user_id = guardian_id
       and verification.verification_type = 'identity'
       and verification.status = 'verified'
       and (verification.expires_at is null or verification.expires_at > now())
  ) or not exists (
    select 1 from public.verification_cases verification
     where verification.user_id = guardian_id
       and verification.verification_type = 'age'
       and verification.status = 'verified'
       and (verification.expires_at is null or verification.expires_at > now())
  ) then raise exception 'verified_adult_guardian_required' using errcode = '42501'; end if;

  select coalesce(jsonb_agg(jsonb_build_object(
    'authorization_id', authorization.id,
    'teen_user_id', teen.id,
    'teen_display_name', coalesce(nullif(btrim(teen.display_name), ''), 'MORT teen'),
    'consent_version', authorization.consent_version,
    'needs_consent', authorization.status = 'teen_requested',
    'requested_at', authorization.teen_requested_at
  ) order by authorization.teen_requested_at), '[]'::jsonb)
  into result
  from private.stripe_guardian_payment_authorizations authorization
  join public.profiles teen on teen.id = authorization.teen_user_id
  join public.guardian_links link
    on link.id = authorization.guardian_link_id
   and link.teen_user_id = authorization.teen_user_id
   and link.guardian_user_id = guardian_id
   and link.status = 'active'
   and link.teen_consent_at is not null
   and link.guardian_consent_at is not null
  where authorization.guardian_user_id = guardian_id
    and authorization.status in ('teen_requested','active')
    and authorization.revoked_at is null
    and (
      authorization.status = 'teen_requested'
      or not exists (
        select 1
          from private.stripe_guardian_recipient_mappings mapping
          join private.stripe_connected_accounts connected
            on connected.id = mapping.connected_account_id
           and connected.user_id = guardian_id
           and connected.environment = mapping.environment
         where mapping.authorization_id = authorization.id
           and mapping.status = 'active'
           and mapping.revoked_at is null
           and connected.onboarding_status = 'complete'
           and connected.details_submitted
           and connected.payouts_enabled
           and connected.transfers_capability_status = 'active'
           and connected.requirements_status = 'satisfied'
      )
    )
    and authorization.environment = (
      select private.stripe_environment_for_mode(mode)
      from private.stripe_runtime_controls where singleton
    );
  return jsonb_build_object('ok', true, 'pending', result);
end;
$$;

revoke all on function public.get_my_stripe_recipient_status() from public, anon;
revoke all on function public.get_my_pending_stripe_guardian_payment_setups() from public, anon;
grant execute on function public.get_my_stripe_recipient_status() to authenticated;
grant execute on function public.get_my_pending_stripe_guardian_payment_setups() to authenticated;

create or replace function public.get_my_stripe_guardian_payment_setup_options()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare result jsonb;
begin
  if auth.uid() is null then raise exception 'authentication_required' using errcode = '42501'; end if;
  if not exists (select 1 from public.profiles where id = auth.uid() and role = 'teen' and account_status = 'active') then
    raise exception 'teen_account_required' using errcode = '42501';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object(
    'guardian_link_id', link.id,
    'guardian_user_id', link.guardian_user_id,
    'guardian_display_name', coalesce(nullif(btrim(guardian.display_name), ''), 'Guardian')
  ) order by link.created_at), '[]'::jsonb)
  into result
  from public.guardian_links link
  join public.profiles guardian on guardian.id = link.guardian_user_id
  where link.teen_user_id = auth.uid()
    and link.status = 'active'
    and link.teen_consent_at is not null
    and link.guardian_consent_at is not null
    and guardian.role = 'guardian'
    and guardian.account_status = 'active';
  return jsonb_build_object('ok', true, 'guardians', result);
end;
$$;
revoke all on function public.get_my_stripe_guardian_payment_setup_options() from public, anon;
grant execute on function public.get_my_stripe_guardian_payment_setup_options() to authenticated;


-- Funding quotes must evaluate the currently authorized guardian-owned account.
create or replace function public.stripe_server_create_job_funding_quote_v1(
  p_payer_id uuid,
  p_contract_id uuid,
  p_request_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_now timestamptz := clock_timestamp();
  v_control private.stripe_runtime_controls%rowtype;
  v_environment text;
  v_contract public.job_contracts%rowtype;
  v_job public.jobs%rowtype;
  v_obligation public.job_payment_obligations%rowtype;
  v_payer public.profiles%rowtype;
  v_worker public.profiles%rowtype;
  v_fee_policy private.stripe_financial_policy_versions%rowtype;
  v_fair record;
  v_account private.stripe_connected_accounts%rowtype;
  v_readiness text;
  v_fee integer;
  v_request_hash text;
  v_existing private.stripe_job_funding_quotes%rowtype;
  v_quote private.stripe_job_funding_quotes%rowtype;
  v_quote_id uuid := gen_random_uuid();
  v_superseded_id uuid;
begin
  perform private.require_stripe_service_role();
  if p_payer_id is null or p_contract_id is null or p_request_id is null then
    raise exception 'funding_quote_identifiers_required';
  end if;
  select * into v_control from private.stripe_runtime_controls where singleton for share;
  v_environment := private.stripe_environment_for_mode(v_control.mode);
  if v_environment is null then raise exception 'stripe_mode_disabled'; end if;
  if not v_control.stripe_payments_enabled or not v_control.stripe_job_funding_enabled then
    raise exception 'stripe_job_funding_disabled';
  end if;
  if v_environment = 'live' and (
    not v_control.stripe_live_mode_enabled or not v_control.live_owner_approved
  ) then
    raise exception 'stripe_live_disabled';
  end if;

  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
    v_environment || ':' || p_payer_id::text || ':' || p_contract_id::text, 0
  ));
  v_request_hash := encode(extensions.digest(
    convert_to(jsonb_build_object('contract_id', p_contract_id)::text, 'utf8'), 'sha256'
  ), 'hex');
  select * into v_existing
  from private.stripe_job_funding_quotes
  where environment = v_environment and payer_id = p_payer_id and request_id = p_request_id;
  if v_existing.id is not null then
    if v_existing.request_payload_sha256 <> v_request_hash then
      raise exception 'funding_quote_request_conflict';
    end if;
    return private.job_funding_quote_dto_v1(v_existing) || jsonb_build_object('idempotent', true);
  end if;

  select * into v_contract from public.job_contracts where id = p_contract_id for share;
  if v_contract.id is null or v_contract.adult_id is null or v_contract.adult_id <> p_payer_id then
    raise exception 'adult_contract_party_required' using errcode = '42501';
  end if;
  if v_contract.status <> 'active' or v_contract.active_version_id is null then
    raise exception 'active_contract_required';
  end if;
  select * into v_job from public.jobs where id = v_contract.job_id for share;
  if v_job.id is null or v_job.poster_id <> p_payer_id then
    raise exception 'fundable_job_required';
  end if;
  select * into v_payer from public.profiles where id = v_contract.adult_id;
  select * into v_worker from public.profiles where id = v_contract.teen_id;
  if v_payer.id is null or v_worker.id is null
     or v_payer.role <> 'adult' or v_worker.role <> 'teen'
     or v_payer.account_status <> 'active' or v_worker.account_status <> 'active' then
    raise exception 'eligible_contract_parties_required';
  end if;
  if v_environment = 'test' and (not v_payer.is_test_account or not v_worker.is_test_account) then
    raise exception 'sandbox_test_contract_required';
  end if;
  select * into v_obligation
  from public.job_payment_obligations
  where contract_id = v_contract.id
    and contract_version_id = v_contract.active_version_id
  for share;
  if v_obligation.id is null or v_obligation.amount_cents <= 0
     or v_obligation.obligated_poster_id <> p_payer_id
     or v_obligation.worker_id <> v_contract.teen_id then
    raise exception 'fundable_obligation_required';
  end if;
  if v_obligation.currency_code <> v_control.currency_code then
    raise exception 'funding_quote_currency_mismatch';
  end if;

  select * into v_fee_policy
  from private.resolve_financial_policy_v1(
    v_environment, 'service_fee', v_obligation.currency_code, 'global', v_now
  );
  if v_fee_policy.id is null then raise exception 'service_fee_policy_missing'; end if;
  select * into v_fair
  from private.evaluate_fair_pay_v1(
    v_obligation.amount_cents, v_environment, v_obligation.currency_code,
    v_job.category, v_now
  );
  if not v_fair.may_continue then raise exception 'fair_pay_rejected'; end if;

  v_fee := private.calculate_mort_service_fee_v1(v_obligation.amount_cents, v_fee_policy.id);
  if v_obligation.amount_cents + v_fee > 100000000 then
    raise exception 'payment_amount_limit_exceeded';
  end if;

  v_account := private.stripe_connected_account_for_teen(v_contract.teen_id, v_environment);
  v_readiness := case
    when v_account.id is null then 'NOT_STARTED'
    when v_account.onboarding_status in ('restricted', 'disconnected')
      or v_account.requirements_status = 'restricted' then 'RESTRICTED'
    when v_account.onboarding_status = 'action_required'
      or v_account.requirements_status in ('currently_due', 'past_due') then 'ACTION_REQUIRED'
    when v_account.onboarding_status = 'complete'
      and v_account.details_submitted and v_account.payouts_enabled
      and v_account.transfers_capability_status = 'active'
      and v_account.requirements_status = 'satisfied'
      and v_account.guardian_requirement_status = 'provider_managed_satisfied'
      then 'READY_FOR_TRANSFER'
    else 'PENDING'
  end;

  update private.stripe_job_funding_quotes
  set state = 'EXPIRED', expired_at = v_now
  where environment = v_environment
    and payer_id = p_payer_id
    and contract_version_id = v_contract.active_version_id
    and state = 'ACTIVE'
    and expires_at <= v_now;

  update private.stripe_job_funding_quotes
  set state = 'SUPERSEDED', superseded_at = v_now
  where environment = v_environment
    and payer_id = p_payer_id
    and contract_version_id = v_contract.active_version_id
    and state = 'ACTIVE'
  returning id into v_superseded_id;

  insert into private.stripe_job_funding_quotes (
    id, environment, payer_id, worker_id, job_id, contract_id,
    contract_version_id, obligation_id, base_pay_cents, service_fee_cents,
    authoritative_total_cents, currency_code, financial_policy_version_id,
    fair_pay_policy_version_id, fair_pay_decision, connected_account_id,
    connected_account_readiness, payment_eligibility, provider_availability,
    request_id, request_payload_sha256, state, created_at, expires_at
  ) values (
    v_quote_id, v_environment, p_payer_id, v_contract.teen_id, v_contract.job_id,
    v_contract.id, v_contract.active_version_id, v_obligation.id,
    v_obligation.amount_cents, v_fee, v_obligation.amount_cents + v_fee,
    v_obligation.currency_code, v_fee_policy.id, v_fair.policy_version_id,
    v_fair.decision, v_account.id, v_readiness,
    v_readiness = 'READY_FOR_TRANSFER', 'NOT_CHECKED', p_request_id,
    v_request_hash, 'ACTIVE', v_now,
    v_now + pg_catalog.make_interval(secs => v_fee_policy.quote_ttl_seconds)
  ) returning * into v_quote;

  if v_superseded_id is not null then
    update private.stripe_job_funding_quotes
    set superseded_by_quote_id = v_quote.id
    where id = v_superseded_id;
  end if;
  return private.job_funding_quote_dto_v1(v_quote) || jsonb_build_object('idempotent', false);
end;
$$;

-- Financial operations require an active teen-to-guardian mapping before an
-- execution claim is issued.
create or replace function public.stripe_server_load_resolution_for_execution(
  p_actor_id uuid,
  p_resolution_id uuid,
  p_environment text,
  p_request_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_control private.stripe_runtime_controls%rowtype;
  v_resolution private.stripe_payment_resolutions%rowtype;
  v_payment private.stripe_job_payment_intents%rowtype;
  v_account private.stripe_connected_accounts%rowtype;
begin
  perform private.require_stripe_service_role();
  if not private.has_stripe_financial_role(p_actor_id, array['payment_operations']) then raise exception 'payment_operations_role_required'; end if;
  select * into v_control from private.stripe_runtime_controls where singleton for share;
  if p_environment <> private.stripe_environment_for_mode(v_control.mode) or p_environment <> 'test' then raise exception 'stripe_live_disabled'; end if;
  if not v_control.stripe_transfers_enabled or not v_control.payouts_approved then raise exception 'stripe_transfers_disabled'; end if;
  select * into v_resolution from private.stripe_payment_resolutions where id = p_resolution_id and environment = p_environment for update;
  if v_resolution.id is null then raise exception 'payment_resolution_not_found'; end if;
  if v_resolution.reviewer_id = p_actor_id then raise exception 'reviewer_financial_operator_separation_required'; end if;
  if v_resolution.status = 'completed' then
    return jsonb_build_object('ok', true, 'replayed', true, 'resolution_id', v_resolution.id, 'status', v_resolution.status);
  end if;
  if v_resolution.status not in ('reviewed_pending_financial_execution', 'financial_execution_started', 'provider_processing') then raise exception 'payment_resolution_not_executable'; end if;
  if v_resolution.execution_request_id is not null and v_resolution.execution_request_id <> p_request_id then raise exception 'resolution_execution_already_claimed'; end if;
  if v_resolution.refund_amount_cents > 0 and not v_control.stripe_refunds_enabled then raise exception 'stripe_refunds_disabled'; end if;
  if v_resolution.dispute_id is not null and exists (
    select 1 from public.payment_disputes dispute where dispute.id = v_resolution.dispute_id and dispute.status not in ('resolved_payment_recommended', 'resolved_partial_payment_recommended')
  ) then raise exception 'resolution_changed_or_reopened'; end if;
  select * into v_payment from private.stripe_job_payment_intents where id = v_resolution.payment_intent_id for update;
  if v_payment.status not in ('funded', 'disputed', 'transfer_pending') then raise exception 'payment_state_blocks_resolution'; end if;
  v_account := private.stripe_connected_account_for_teen(v_payment.teen_id, p_environment);
  if v_account.id is not null and (
    v_account.onboarding_status <> 'complete' or not v_account.payouts_enabled
    or v_account.transfers_capability_status <> 'active'
    or v_account.requirements_status <> 'satisfied'
  ) then v_account := null; end if;
  if v_account.id is null then raise exception 'eligible_connected_account_required'; end if;
  update private.stripe_payment_resolutions set
    status = 'financial_execution_started', financial_operator_id = p_actor_id,
    execution_request_id = p_request_id, updated_at = now()
  where id = v_resolution.id returning * into v_resolution;
  insert into private.stripe_financial_audit_events(actor_id, environment, event_type, subject_type, subject_id, safe_reason_code, field_names)
  values (p_actor_id, p_environment, 'resolution_execution_claimed', 'stripe_payment_resolution', v_resolution.id, 'server_resolution_loaded', array['financial_operator_id', 'execution_request_id']);
  return jsonb_build_object(
    'ok', true, 'replayed', false, 'resolution_id', v_resolution.id,
    'transfer_amount_cents', v_resolution.transfer_amount_cents,
    'refund_amount_cents', v_resolution.refund_amount_cents,
    'currency_code', v_resolution.currency_code,
    'provider_connected_account_id', v_account.provider_account_id,
    'provider_source_charge_id', v_payment.provider_charge_id,
    'provider_payment_intent_id', v_payment.provider_payment_intent_id,
    'transfer_idempotency_key', v_resolution.transfer_idempotency_key,
    'refund_idempotency_key', v_resolution.refund_idempotency_key
  );
end;
$$;

-- Provider results must remain reconcilable against the historical destination
-- even if a guardian revokes authorization after a transfer has already started.
create or replace function public.stripe_server_record_resolution_result(
  p_resolution_id uuid,
  p_environment text,
  p_provider_transfer_id text,
  p_provider_refund_id text,
  p_provider_status text,
  p_safe_failure_code text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_resolution private.stripe_payment_resolutions%rowtype;
  v_payment private.stripe_job_payment_intents%rowtype;
  v_account private.stripe_connected_accounts%rowtype;
  v_status text;
begin
  perform private.require_stripe_service_role();
  select * into v_resolution from private.stripe_payment_resolutions where id = p_resolution_id and environment = p_environment for update;
  if v_resolution.id is null then raise exception 'payment_resolution_not_found'; end if;
  if v_resolution.status = 'completed' then return jsonb_build_object('ok', true, 'replayed', true, 'status', v_resolution.status); end if;
  if v_resolution.status not in ('financial_execution_started', 'provider_processing') then raise exception 'resolution_execution_not_claimed'; end if;
  select * into v_payment from private.stripe_job_payment_intents where id = v_resolution.payment_intent_id for update;
  -- Keep historical mapping lookup so a transfer already executed at Stripe
  -- can still be reconciled if guardian authorization was revoked mid-flight.
  select connected.* into v_account
    from private.stripe_guardian_recipient_mappings mapping
    join private.stripe_connected_accounts connected
      on connected.id = mapping.connected_account_id
     and connected.user_id = mapping.guardian_user_id
     and connected.environment = mapping.environment
   where mapping.teen_user_id = v_payment.teen_id
     and mapping.environment = p_environment
   order by mapping.created_at desc
   limit 1;
  if v_resolution.transfer_amount_cents > 0 and p_provider_transfer_id !~ '^tr_[A-Za-z0-9]+$' then raise exception 'provider_transfer_reference_required'; end if;
  if v_resolution.refund_amount_cents > 0 and p_provider_refund_id !~ '^re_[A-Za-z0-9]+$' then raise exception 'provider_refund_reference_required'; end if;
  v_status := case p_provider_status when 'succeeded' then 'completed' when 'processing' then 'provider_processing' else 'failed' end;
  if p_provider_status = 'succeeded' and v_resolution.transfer_amount_cents > 0 then
    if v_account.id is null then raise exception 'guardian_destination_reconciliation_required'; end if;
    insert into private.stripe_job_transfers(
      payment_intent_id, connected_account_id, environment, amount_cents, currency_code,
      provider_transfer_id, provider_source_charge_id, idempotency_key, eligibility_path, status, transferred_at
    ) values (
      v_payment.id, v_account.id, p_environment, v_resolution.transfer_amount_cents, v_resolution.currency_code,
      p_provider_transfer_id, v_payment.provider_charge_id, v_resolution.transfer_idempotency_key,
      v_resolution.eligibility_path, 'paid', now()
    ) on conflict (payment_intent_id) do update set
      provider_transfer_id = coalesce(private.stripe_job_transfers.provider_transfer_id, excluded.provider_transfer_id),
      status = 'paid', transferred_at = coalesce(private.stripe_job_transfers.transferred_at, now()), updated_at = now();
  end if;
  if p_provider_status = 'succeeded' and v_resolution.refund_amount_cents > 0 then
    insert into private.stripe_job_refunds(payment_intent_id, requested_by, environment, amount_cents, provider_refund_id, idempotency_key, reason_code, status)
    values (v_payment.id, v_resolution.financial_operator_id, p_environment, v_resolution.refund_amount_cents, p_provider_refund_id, v_resolution.refund_idempotency_key, 'reviewed_partial_resolution', 'succeeded')
    on conflict (environment, idempotency_key) do update set provider_refund_id = excluded.provider_refund_id, status = 'succeeded', updated_at = now();
  end if;
  update private.stripe_payment_resolutions set
    status = v_status, provider_transfer_id = p_provider_transfer_id,
    provider_refund_id = p_provider_refund_id, safe_failure_code = left(p_safe_failure_code, 120),
    executed_at = case when v_status = 'completed' then now() else executed_at end, updated_at = now()
  where id = v_resolution.id returning * into v_resolution;
  if v_status = 'completed' then
    update private.stripe_job_payment_intents set status = case when v_resolution.refund_amount_cents > 0 then 'partially_refunded' else 'transferred' end, updated_at = now() where id = v_payment.id;
    update public.job_contracts set status = 'completed', closed_at = now() where id = v_resolution.contract_id;
    update public.applications set status = 'completed', updated_at = now() where id = (select application_id from public.job_contracts where id = v_resolution.contract_id);
    update public.jobs set status = 'closed', updated_at = now() where id = (select job_id from public.job_contracts where id = v_resolution.contract_id);
    update public.job_arrival_handshakes set execution_state = 'completed', updated_at = now() where application_id = (select application_id from public.job_contracts where id = v_resolution.contract_id);
    update public.job_payment_obligations set status = 'due', became_due_at = coalesce(became_due_at, now()) where id = v_payment.obligation_id and status in ('pending_release', 'disputed');
    if v_resolution.dispute_id is not null then
      insert into public.payment_dispute_timeline(dispute_id, actor_id, event_type, event_summary)
      values (v_resolution.dispute_id, v_resolution.financial_operator_id, 'provider_resolution_completed', 'The approved server resolution completed through the payment provider.');
    end if;
  end if;
  insert into private.stripe_financial_audit_events(actor_id, environment, event_type, subject_type, subject_id, safe_reason_code, field_names)
  values (v_resolution.financial_operator_id, p_environment, 'resolution_provider_result', 'stripe_payment_resolution', v_resolution.id, v_status, array['status', 'provider_transfer_id', 'provider_refund_id']);
  return jsonb_build_object('ok', true, 'replayed', false, 'resolution_id', v_resolution.id, 'status', v_resolution.status);
end;
$$;

revoke all on function public.stripe_server_create_job_funding_quote_v1(uuid,uuid,uuid)
  from public, anon, authenticated;
grant execute on function public.stripe_server_create_job_funding_quote_v1(uuid,uuid,uuid)
  to service_role;
revoke all on function public.stripe_server_load_resolution_for_execution(uuid,uuid,text,uuid)
  from public, anon, authenticated;
grant execute on function public.stripe_server_load_resolution_for_execution(uuid,uuid,text,uuid)
  to service_role;
revoke all on function public.stripe_server_record_resolution_result(uuid,text,text,text,text,text)
  from public, anon, authenticated;
grant execute on function public.stripe_server_record_resolution_result(uuid,text,text,text,text,text)
  to service_role;
),
  status text not null default 'teen_requested'
    check (status in ('teen_requested','active','revoked','review_required')),
  teen_requested_at timestamptz not null default now(),
  guardian_accepted_at timestamptz,
  guardian_accepted_by uuid references auth.users(id) on delete restrict,
  revoked_at timestamptz,
  revoked_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check ((status = 'active') = (guardian_accepted_at is not null and revoked_at is null)),
  unique (teen_user_id, guardian_user_id, environment, consent_version)
);

create unique index stripe_guardian_payment_auth_active_teen_env
  on private.stripe_guardian_payment_authorizations(teen_user_id, environment)
  where status = 'active';

create table private.stripe_guardian_recipient_mappings (
  id uuid primary key default gen_random_uuid(),
  teen_user_id uuid not null references auth.users(id) on delete restrict,
  guardian_user_id uuid not null references auth.users(id) on delete restrict,
  connected_account_id uuid not null references private.stripe_connected_accounts(id) on delete restrict,
  authorization_id uuid not null references private.stripe_guardian_payment_authorizations(id) on delete restrict,
  environment text not null check (environment in ('test','live')),
  status text not null default 'active' check (status in ('active','revoked','review_required')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  revoked_at timestamptz,
  unique (teen_user_id, environment),
  check ((status = 'revoked') = (revoked_at is not null))
);

create index stripe_guardian_recipient_account_idx
  on private.stripe_guardian_recipient_mappings(connected_account_id, environment, status);
create index stripe_guardian_recipient_owner_idx
  on private.stripe_guardian_recipient_mappings(guardian_user_id, environment, status);

alter table private.stripe_guardian_payment_authorizations enable row level security;
alter table private.stripe_guardian_payment_authorizations force row level security;
alter table private.stripe_guardian_recipient_mappings enable row level security;
alter table private.stripe_guardian_recipient_mappings force row level security;

revoke all on private.stripe_guardian_payment_authorizations from public, anon, authenticated;
revoke all on private.stripe_guardian_recipient_mappings from public, anon, authenticated;
grant select, insert, update, delete on private.stripe_guardian_payment_authorizations to service_role;
grant select, insert, update, delete on private.stripe_guardian_recipient_mappings to service_role;

-- A teen must initiate payment-specific setup. An active Guardian Mode link alone
-- is not sufficient authorization to create a Stripe account or receive transfers.
create or replace function public.stripe_server_record_transfer(
  p_contract_id uuid, p_environment text, p_eligibility_path text,
  p_provider_transfer_id text, p_provider_status text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  control private.stripe_runtime_controls%rowtype;
  contract public.job_contracts%rowtype;
  payment private.stripe_job_payment_intents%rowtype;
  account private.stripe_connected_accounts%rowtype;
  transfer private.stripe_job_transfers%rowtype;
  mapped_status text;
  idempotency text;
begin
  perform private.require_stripe_service_role();
  if p_provider_transfer_id is null or p_provider_transfer_id !~ '^tr_[A-Za-z0-9]+$' then
    raise exception 'provider_transfer_reference_required';
  end if;
  select * into control from private.stripe_runtime_controls where singleton for share;
  if p_environment <> private.stripe_environment_for_mode(control.mode) then
    raise exception 'stripe_environment_mismatch';
  end if;
  if not control.stripe_transfers_enabled or not control.payouts_approved then
    raise exception 'stripe_transfers_disabled';
  end if;
  if p_environment = 'live' and (
    not control.stripe_live_mode_enabled or not control.live_owner_approved
  ) then raise exception 'stripe_live_disabled'; end if;

  select * into contract from public.job_contracts where id = p_contract_id for share;
  if contract.id is null then raise exception 'contract_not_found'; end if;
  select * into payment from private.stripe_job_payment_intents
   where contract_id = contract.id and environment = p_environment
   order by created_at desc limit 1 for update;
  if payment.id is null then raise exception 'payment_intent_not_found'; end if;

  -- Historical mapping is used only to reconcile the exact provider transfer.
  select connected.* into account
    from private.stripe_guardian_recipient_mappings mapping
    join private.stripe_connected_accounts connected
      on connected.id = mapping.connected_account_id
     and connected.user_id = mapping.guardian_user_id
     and connected.environment = mapping.environment
   where mapping.teen_user_id = contract.teen_id
     and mapping.environment = p_environment
   order by mapping.created_at desc
   limit 1;
  if account.id is null then raise exception 'guardian_destination_reconciliation_required'; end if;

  if p_eligibility_path not in ('mutual_completion_confirmed', 'completion_confirmed_after_review', 'completion_without_code_approved', 'partial_completion_approved', 'authorized_safety_exit_payment') then
    raise exception 'invalid_transfer_eligibility_path';
  end if;
  mapped_status := case p_provider_status
    when 'paid' then 'paid'
    when 'failed' then 'failed'
    else 'created'
  end;
  idempotency := p_environment || ':job:' || contract.id::text || ':transfer:1';

  insert into private.stripe_job_transfers(
    payment_intent_id, connected_account_id, environment, amount_cents, currency_code,
    provider_transfer_id, provider_source_charge_id, idempotency_key, eligibility_path,
    status, transferred_at
  ) values (
    payment.id, account.id, p_environment, payment.earnings_amount_cents,
    payment.currency_code, p_provider_transfer_id, payment.provider_charge_id,
    idempotency, p_eligibility_path, mapped_status,
    case when mapped_status in ('created','paid') then now() else null end
  )
  on conflict (payment_intent_id) do update set
    provider_transfer_id = excluded.provider_transfer_id,
    status = excluded.status,
    updated_at = now(),
    transferred_at = coalesce(private.stripe_job_transfers.transferred_at, excluded.transferred_at)
  where private.stripe_job_transfers.provider_transfer_id is null
     or private.stripe_job_transfers.provider_transfer_id = excluded.provider_transfer_id
  returning * into transfer;
  if transfer.id is null then raise exception 'stripe_transfer_reference_conflict'; end if;

  update private.stripe_job_payment_intents
     set status = case when mapped_status = 'failed' then 'transfer_failed' else 'transferred' end,
         updated_at = now()
   where id = payment.id;
  return jsonb_build_object('ok', true, 'transfer_record_id', transfer.id, 'status', transfer.status);
end;
$$;

revoke all on function public.stripe_server_record_transfer(uuid,text,text,text,text)
  from public, anon, authenticated;
grant execute on function public.stripe_server_record_transfer(uuid,text,text,text,text)
  to service_role;
),
  guardian_consent_text_sha256 text check (guardian_consent_text_sha256 is null or guardian_consent_text_sha256 ~ '^[a-f0-9]{64}
  status text not null default 'teen_requested' check (status in ('teen_requested','active','revoked','review_required')),
  teen_requested_at timestamptz not null default now(),
  guardian_accepted_at timestamptz,
  guardian_accepted_by uuid references auth.users(id) on delete restrict,
  revoked_at timestamptz,
  revoked_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint stripe_guardian_payment_authorization_active_check
    check (status <> 'active' or (guardian_accepted_at is not null and revoked_at is null)),
  constraint stripe_guardian_payment_authorization_revoked_check
    check (status <> 'revoked' or revoked_at is not null),
  unique (teen_user_id, guardian_user_id, environment, consent_version)
);

create unique index stripe_guardian_payment_auth_active_teen_env
  on private.stripe_guardian_payment_authorizations(teen_user_id, environment)
  where status = 'active';

create table private.stripe_guardian_recipient_mappings (
  id uuid primary key default gen_random_uuid(),
  teen_user_id uuid not null references auth.users(id) on delete restrict,
  guardian_user_id uuid not null references auth.users(id) on delete restrict,
  connected_account_id uuid not null references private.stripe_connected_accounts(id) on delete restrict,
  authorization_id uuid not null references private.stripe_guardian_payment_authorizations(id) on delete restrict,
  environment text not null check (environment in ('test','live')),
  status text not null default 'active' check (status in ('active','revoked','review_required')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  revoked_at timestamptz,
  unique (teen_user_id, environment),
  check ((status = 'revoked') = (revoked_at is not null))
);

create index stripe_guardian_recipient_account_idx
  on private.stripe_guardian_recipient_mappings(connected_account_id, environment, status);
create index stripe_guardian_recipient_owner_idx
  on private.stripe_guardian_recipient_mappings(guardian_user_id, environment, status);

alter table private.stripe_guardian_payment_authorizations enable row level security;
alter table private.stripe_guardian_payment_authorizations force row level security;
alter table private.stripe_guardian_recipient_mappings enable row level security;
alter table private.stripe_guardian_recipient_mappings force row level security;

revoke all on private.stripe_guardian_payment_authorizations from public, anon, authenticated;
revoke all on private.stripe_guardian_recipient_mappings from public, anon, authenticated;
grant select, insert, update, delete on private.stripe_guardian_payment_authorizations to service_role;
grant select, insert, update, delete on private.stripe_guardian_recipient_mappings to service_role;

-- A teen must initiate payment-specific setup. An active Guardian Mode link alone
-- is not sufficient authorization to create a Stripe account or receive transfers.
create or replace function public.request_stripe_guardian_payment_setup(
  p_guardian_link_id uuid,
  p_environment text default 'test'
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  teen public.profiles%rowtype;
  link public.guardian_links%rowtype;
  control private.stripe_runtime_controls%rowtype;
  auth_record private.stripe_guardian_payment_authorizations%rowtype;
  consent_version constant text := 'mort_guardian_connect_v2_2026-12-05';
begin
  if auth.uid() is null then raise exception 'authentication_required' using errcode = '42501'; end if;
  select * into teen from public.profiles where id = auth.uid();
  if teen.id is null or teen.role <> 'teen' or teen.account_status <> 'active' then
    raise exception 'eligible_teen_required' using errcode = '42501';
  end if;
  if teen.date_of_birth is null
     or date_part('year', age(current_date, teen.date_of_birth)) < 13
     or date_part('year', age(current_date, teen.date_of_birth)) >= 18 then
    raise exception 'teen_age_required' using errcode = '42501';
  end if;
  select * into link from public.guardian_links
   where id = p_guardian_link_id and teen_user_id = auth.uid()
     and status = 'active' and teen_consent_at is not null and guardian_consent_at is not null;
  if link.id is null then raise exception 'active_mutual_guardian_link_required' using errcode = '42501'; end if;

  select * into control from private.stripe_runtime_controls where singleton;
  if p_environment <> private.stripe_environment_for_mode(control.mode) then
    raise exception 'stripe_environment_mismatch';
  end if;
  if not control.stripe_connected_onboarding_enabled or not control.connected_accounts_approved then
    raise exception 'stripe_connected_onboarding_disabled';
  end if;
  if p_environment = 'live' and (not control.stripe_live_mode_enabled or not control.live_owner_approved) then
    raise exception 'stripe_live_disabled';
  end if;
  if p_environment = 'test' and (control.mode <> 'sandbox' or not control.sandbox_provider_qa_approved) then
    raise exception 'sandbox_provider_qa_not_approved';
  end if;

  insert into private.stripe_guardian_payment_authorizations(
    teen_user_id, guardian_user_id, guardian_link_id, environment, consent_version,
    consent_text_sha256, status, teen_requested_at, updated_at
  ) values (
    auth.uid(), link.guardian_user_id, link.id, p_environment, consent_version,
    encode(extensions.digest(convert_to(
      'I confirm I am {teen_name}’s legal guardian and at least 18 years old. I authorize MORT to associate the teen marketplace earnings with a Stripe Express connected account opened in my own legal name. I will provide accurate identity and payout details directly to Stripe and accept the applicable Stripe connected account agreement. I understand Stripe pays out to the bank account attached to my guardian-owned connected account; MORT records the teen marketplace earnings separately, and I am responsible for handling the teen funds in accordance with applicable law. MORT may use this account as the recipient destination for eligible transfers for the teen completed marketplace gigs. This authorization is separate from optional Guardian Mode and may be revoked in MORT, which blocks future transfers but does not reverse transfers already sent.',
      'utf8'
    ), 'sha256'), 'hex'),
    'teen_requested', now(), now()
  )
  on conflict (teen_user_id, guardian_user_id, environment, consent_version)
  do update set status = case
      when private.stripe_guardian_payment_authorizations.status = 'revoked' then 'teen_requested'
      else private.stripe_guardian_payment_authorizations.status end,
    teen_requested_at = case
      when private.stripe_guardian_payment_authorizations.status = 'revoked' then now()
      else private.stripe_guardian_payment_authorizations.teen_requested_at end,
    guardian_accepted_at = case
      when private.stripe_guardian_payment_authorizations.status = 'revoked' then null
      else private.stripe_guardian_payment_authorizations.guardian_accepted_at end,
    guardian_accepted_by = case
      when private.stripe_guardian_payment_authorizations.status = 'revoked' then null
      else private.stripe_guardian_payment_authorizations.guardian_accepted_by end,
    revoked_at = null, revoked_by = null, updated_at = now()
  returning * into auth_record;

  insert into private.stripe_financial_audit_events(
    actor_id, environment, event_type, subject_type, subject_id, field_names
  ) values (
    auth.uid(), p_environment, 'guardian_payment_setup_requested',
    'guardian_payment_authorization', auth_record.id, array['status','teen_requested_at']
  );
  return jsonb_build_object('ok', true, 'authorization_id', auth_record.id,
    'status', auth_record.status, 'consent_version', auth_record.consent_version);
end;
$$;

create or replace function public.accept_stripe_guardian_payment_setup(
  p_authorization_id uuid,
  p_consent_version text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  auth_record private.stripe_guardian_payment_authorizations%rowtype;
  guardian public.profiles%rowtype;
  teen public.profiles%rowtype;
  link public.guardian_links%rowtype;
begin
  if auth.uid() is null then raise exception 'authentication_required' using errcode = '42501'; end if;
  select * into auth_record from private.stripe_guardian_payment_authorizations
   where id = p_authorization_id for update;
  if auth_record.id is null then raise exception 'payment_authorization_not_found'; end if;
  if auth_record.guardian_user_id <> auth.uid() then
    raise exception 'guardian_authorization_actor_required' using errcode = '42501';
  end if;
  if auth_record.consent_version <> p_consent_version then raise exception 'consent_version_mismatch'; end if;
  if auth_record.status <> 'teen_requested' or auth_record.guardian_accepted_at is not null then
    raise exception 'payment_authorization_not_pending';
  end if;

  select * into guardian from public.profiles where id = auth.uid();
  select * into teen from public.profiles where id = auth_record.teen_user_id;
  if guardian.id is null or guardian.role <> 'guardian' or guardian.account_status <> 'active' then
    raise exception 'active_guardian_required' using errcode = '42501';
  end if;
  if guardian.date_of_birth is null or guardian.date_of_birth > (current_date - interval '18 years')::date then
    raise exception 'verified_adult_guardian_required' using errcode = '42501';
  end if;
  if guardian.verification_status <> 'approved'
     or not exists (
       select 1 from public.verification_cases verification
        where verification.user_id = guardian.id
          and verification.verification_type = 'identity'
          and verification.status = 'verified'
          and (verification.expires_at is null or verification.expires_at > now())
     )
     or not exists (
       select 1 from public.verification_cases verification
        where verification.user_id = guardian.id
          and verification.verification_type = 'age'
          and verification.status = 'verified'
          and (verification.expires_at is null or verification.expires_at > now())
     ) then
    raise exception 'verified_guardian_identity_required' using errcode = '42501';
  end if;
  if teen.id is null or teen.role <> 'teen' or teen.account_status <> 'active'
     or teen.date_of_birth is null
     or date_part('year', age(current_date, teen.date_of_birth)) < 13
     or date_part('year', age(current_date, teen.date_of_birth)) >= 18 then
    raise exception 'eligible_teen_required';
  end if;
  select * into link from public.guardian_links
   where id = auth_record.guardian_link_id
     and teen_user_id = auth_record.teen_user_id
     and guardian_user_id = auth.uid()
     and status = 'active'
     and teen_consent_at is not null
     and guardian_consent_at is not null;
  if link.id is null then raise exception 'active_mutual_guardian_link_required'; end if;

  update private.stripe_guardian_payment_authorizations
     set status = 'active', guardian_accepted_at = now(),
         guardian_accepted_by = auth.uid(), updated_at = now()
   where id = auth_record.id
   returning * into auth_record;
  insert into private.stripe_financial_audit_events(
    actor_id, environment, event_type, subject_type, subject_id, field_names
  ) values (
    auth.uid(), auth_record.environment, 'guardian_payment_setup_accepted',
    'guardian_payment_authorization', auth_record.id,
    array['status','guardian_accepted_at','guardian_accepted_by','consent_version','consent_text_sha256']
  );
  return jsonb_build_object('ok', true, 'authorization_id', auth_record.id,
    'status', auth_record.status, 'consent_version', auth_record.consent_version);
end;
$$;

create or replace function public.revoke_stripe_guardian_payment_setup(p_authorization_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare auth_record private.stripe_guardian_payment_authorizations%rowtype;
begin
  if auth.uid() is null then raise exception 'authentication_required' using errcode = '42501'; end if;
  select * into auth_record from private.stripe_guardian_payment_authorizations
   where id = p_authorization_id for update;
  if auth_record.id is null then raise exception 'payment_authorization_not_found'; end if;
  if auth.uid() not in (auth_record.teen_user_id, auth_record.guardian_user_id) then
    raise exception 'payment_authorization_party_required' using errcode = '42501';
  end if;
  update private.stripe_guardian_payment_authorizations
     set status = 'revoked', revoked_at = now(), revoked_by = auth.uid(), updated_at = now()
   where id = auth_record.id;
  update private.stripe_guardian_recipient_mappings
     set status = 'revoked', revoked_at = now(), updated_at = now()
   where authorization_id = auth_record.id and status = 'active';
  insert into private.stripe_financial_audit_events(
    actor_id, environment, event_type, subject_type, subject_id, field_names
  ) values (
    auth.uid(), auth_record.environment, 'guardian_payment_setup_revoked',
    'guardian_payment_authorization', auth_record.id, array['status','revoked_at','revoked_by']
  );
  return jsonb_build_object('ok', true, 'status', 'revoked');
end;
$$;

revoke all on function public.request_stripe_guardian_payment_setup(uuid,text) from public, anon;
revoke all on function public.accept_stripe_guardian_payment_setup(uuid,text) from public, anon;
revoke all on function public.revoke_stripe_guardian_payment_setup(uuid) from public, anon;
grant execute on function public.request_stripe_guardian_payment_setup(uuid,text) to authenticated;
grant execute on function public.accept_stripe_guardian_payment_setup(uuid,text) to authenticated;
grant execute on function public.revoke_stripe_guardian_payment_setup(uuid) to authenticated;

-- Service-only preparation. Stripe account owner is the guardian; the teen ID
-- is only a marketplace beneficiary mapping and never a Stripe legal identity.
create or replace function public.stripe_server_prepare_guardian_connected_account(
  p_guardian_user_id uuid, p_teen_user_id uuid, p_environment text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  guardian public.profiles%rowtype;
  teen public.profiles%rowtype;
  link public.guardian_links%rowtype;
  auth_record private.stripe_guardian_payment_authorizations%rowtype;
  account private.stripe_connected_accounts%rowtype;
  control private.stripe_runtime_controls%rowtype;
begin
  perform private.require_stripe_service_role();
  select * into control from private.stripe_runtime_controls where singleton for share;
  if p_environment is distinct from private.stripe_environment_for_mode(control.mode) then
    raise exception 'stripe_environment_mismatch';
  end if;
  if not control.stripe_connected_onboarding_enabled or not control.connected_accounts_approved then
    raise exception 'stripe_connected_onboarding_disabled';
  end if;
  if p_environment = 'live' and (not control.stripe_live_mode_enabled or not control.live_owner_approved) then
    raise exception 'stripe_live_disabled';
  end if;
  if p_environment = 'test' and (
    control.mode <> 'sandbox' or not control.sandbox_provider_qa_approved
    or control.stripe_live_mode_enabled or control.live_owner_approved
  ) then raise exception 'sandbox_provider_qa_not_approved'; end if;

  select * into guardian from public.profiles where id = p_guardian_user_id;
  select * into teen from public.profiles where id = p_teen_user_id;
  if guardian.id is null or guardian.role <> 'guardian' or guardian.account_status <> 'active' then
    raise exception 'active_guardian_required';
  end if;
  if guardian.date_of_birth is null or guardian.date_of_birth > (current_date - interval '18 years')::date then
    raise exception 'verified_adult_guardian_required';
  end if;
  if guardian.verification_status <> 'approved'
     or not exists (
       select 1 from public.verification_cases verification
        where verification.user_id = guardian.id
          and verification.verification_type = 'identity'
          and verification.status = 'verified'
          and (verification.expires_at is null or verification.expires_at > now())
     )
     or not exists (
       select 1 from public.verification_cases verification
        where verification.user_id = guardian.id
          and verification.verification_type = 'age'
          and verification.status = 'verified'
          and (verification.expires_at is null or verification.expires_at > now())
     ) then raise exception 'verified_guardian_identity_required'; end if;
  if teen.id is null or teen.role <> 'teen' or teen.account_status <> 'active' then
    raise exception 'eligible_teen_required';
  end if;
  if teen.date_of_birth is null
     or date_part('year', age(current_date, teen.date_of_birth)) < 13
     or date_part('year', age(current_date, teen.date_of_birth)) >= 18 then
    raise exception 'teen_age_required';
  end if;
  select * into link from public.guardian_links
   where teen_user_id = p_teen_user_id and guardian_user_id = p_guardian_user_id
     and status = 'active' and teen_consent_at is not null and guardian_consent_at is not null;
  if link.id is null then raise exception 'active_mutual_guardian_link_required'; end if;
  select * into auth_record from private.stripe_guardian_payment_authorizations
   where teen_user_id = p_teen_user_id and guardian_user_id = p_guardian_user_id
     and guardian_link_id = link.id and environment = p_environment
     and status = 'active' and teen_requested_at is not null
     and guardian_accepted_at is not null and revoked_at is null
   order by guardian_accepted_at desc limit 1;
  if auth_record.id is null then raise exception 'payment_specific_guardian_consent_required'; end if;

  if p_environment = 'test' and not exists (
    select 1 from auth.users guardian_auth
    join auth.users teen_auth on teen_auth.id = p_teen_user_id
    where guardian_auth.id = p_guardian_user_id
      and guardian_auth.email_confirmed_at is not null
      and teen_auth.email_confirmed_at is not null
      and lower(split_part(guardian_auth.email, '@', 2)) = 'qa.mortapp.org'
      and lower(split_part(teen_auth.email, '@', 2)) = 'qa.mortapp.org'
  ) then raise exception 'sandbox_test_account_required'; end if;

  -- Do not share one guardian-owned Stripe account across multiple teen
  -- providers until Stripe has explicitly approved that exact arrangement.
  if exists (
    select 1 from private.stripe_guardian_recipient_mappings mapping
     where mapping.guardian_user_id = p_guardian_user_id
       and mapping.environment = p_environment
       and mapping.teen_user_id <> p_teen_user_id
  ) then raise exception 'guardian_multi_teen_account_mapping_not_approved'; end if;

  select * into account from private.stripe_connected_accounts
   where user_id = p_guardian_user_id and environment = p_environment;
  return jsonb_build_object(
    'ok', true, 'existing', account.id is not null,
    'provider_account_id', account.provider_account_id,
    'connected_account_record_id', account.id,
    'guardian_user_id', p_guardian_user_id,
    'teen_user_id', p_teen_user_id,
    'authorization_id', auth_record.id,
    'environment', p_environment
  );
end;
$$;

create or replace function public.stripe_server_record_guardian_connected_account(
  p_guardian_user_id uuid, p_teen_user_id uuid, p_environment text,
  p_provider_account_id text, p_country text default 'US',
  p_default_currency text default 'USD'
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  prepared jsonb;
  account private.stripe_connected_accounts%rowtype;
  auth_record private.stripe_guardian_payment_authorizations%rowtype;
  mapping private.stripe_guardian_recipient_mappings%rowtype;
begin
  perform private.require_stripe_service_role();
  prepared := public.stripe_server_prepare_guardian_connected_account(
    p_guardian_user_id, p_teen_user_id, p_environment
  );
  if p_provider_account_id is null or p_provider_account_id !~ '^acct_[A-Za-z0-9]+$' then
    raise exception 'provider_account_reference_required';
  end if;
  if prepared->>'existing' = 'true'
     and prepared->>'provider_account_id' is distinct from p_provider_account_id then
    raise exception 'guardian_connected_account_reference_conflict';
  end if;

  insert into private.stripe_connected_accounts(
    user_id, environment, provider_account_id, country, default_currency
  ) values (
    p_guardian_user_id, p_environment, p_provider_account_id,
    upper(p_country), upper(p_default_currency)
  )
  on conflict (user_id, environment) do update
    set updated_at = now()
    where private.stripe_connected_accounts.provider_account_id = excluded.provider_account_id
  returning * into account;
  if account.id is null then raise exception 'guardian_connected_account_reference_conflict'; end if;

  select * into auth_record from private.stripe_guardian_payment_authorizations
   where id = (prepared->>'authorization_id')::uuid and status = 'active' for share;
  if auth_record.id is null then raise exception 'payment_specific_guardian_consent_required'; end if;

  insert into private.stripe_guardian_recipient_mappings(
    teen_user_id, guardian_user_id, connected_account_id, authorization_id, environment, status
  ) values (
    p_teen_user_id, p_guardian_user_id, account.id, auth_record.id, p_environment, 'active'
  )
  on conflict (teen_user_id, environment) do update
    set guardian_user_id = excluded.guardian_user_id,
        connected_account_id = excluded.connected_account_id,
        authorization_id = excluded.authorization_id,
        status = 'active', revoked_at = null, updated_at = now()
    where private.stripe_guardian_recipient_mappings.status = 'revoked'
       or (private.stripe_guardian_recipient_mappings.guardian_user_id = excluded.guardian_user_id
           and private.stripe_guardian_recipient_mappings.connected_account_id = excluded.connected_account_id)
  returning * into mapping;
  if mapping.id is null then raise exception 'active_recipient_mapping_conflict'; end if;

  insert into private.stripe_financial_audit_events(
    actor_id, environment, event_type, subject_type, subject_id, field_names
  ) values (
    p_guardian_user_id, p_environment, 'guardian_owned_connected_account_recorded',
    'connected_account', account.id,
    array['guardian_user_id','teen_user_id','provider_account_id','authorization_id']
  );
  return jsonb_build_object('ok', true, 'connected_account_record_id', account.id,
    'recipient_mapping_id', mapping.id, 'guardian_user_id', p_guardian_user_id,
    'teen_user_id', p_teen_user_id);
end;
$$;

create or replace function public.stripe_server_prepare_connected_account(
  p_user_id uuid, p_environment text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform private.require_stripe_service_role();
  raise exception 'guardian_owned_connect_required';
end;
$$;

revoke all on function public.stripe_server_prepare_guardian_connected_account(uuid,uuid,text)
  from public, anon, authenticated;
revoke all on function public.stripe_server_record_guardian_connected_account(uuid,uuid,text,text,text,text)
  from public, anon, authenticated;
revoke all on function public.stripe_server_prepare_connected_account(uuid,text)
  from public, anon, authenticated;
grant execute on function public.stripe_server_prepare_guardian_connected_account(uuid,uuid,text)
  to service_role;
grant execute on function public.stripe_server_record_guardian_connected_account(uuid,uuid,text,text,text,text)
  to service_role;
grant execute on function public.stripe_server_prepare_connected_account(uuid,text)
  to service_role;

-- A transfer can only resolve to a guardian-owned account through the current
-- payment-specific consent mapping and a still-active mutually-consented link.
create or replace function private.stripe_connected_account_for_teen(
  p_teen_user_id uuid, p_environment text
)
returns private.stripe_connected_accounts
language plpgsql
stable
security definer
set search_path = ''
as $$
declare account private.stripe_connected_accounts%rowtype;
begin
  perform private.require_stripe_service_role();
  select connected.* into account
    from private.stripe_guardian_recipient_mappings mapping
    join private.stripe_connected_accounts connected
      on connected.id = mapping.connected_account_id
     and connected.user_id = mapping.guardian_user_id
     and connected.environment = mapping.environment
    join private.stripe_guardian_payment_authorizations authorization
      on authorization.id = mapping.authorization_id
     and authorization.teen_user_id = mapping.teen_user_id
     and authorization.guardian_user_id = mapping.guardian_user_id
     and authorization.environment = mapping.environment
     and authorization.status = 'active'
     and authorization.guardian_accepted_at is not null
     and authorization.revoked_at is null
    join public.guardian_links link
      on link.id = authorization.guardian_link_id
     and link.teen_user_id = mapping.teen_user_id
     and link.guardian_user_id = mapping.guardian_user_id
     and link.status = 'active'
     and link.teen_consent_at is not null
     and link.guardian_consent_at is not null
    join public.profiles guardian
      on guardian.id = mapping.guardian_user_id
     and guardian.role = 'guardian'
     and guardian.account_status = 'active'
     and guardian.verification_status = 'approved'
     and guardian.date_of_birth <= (current_date - interval '18 years')::date
    join public.profiles teen
      on teen.id = mapping.teen_user_id
     and teen.role = 'teen'
     and teen.account_status = 'active'
     and teen.date_of_birth > (current_date - interval '18 years')::date
     and teen.date_of_birth <= (current_date - interval '13 years')::date
   where mapping.teen_user_id = p_teen_user_id
     and mapping.environment = p_environment
     and mapping.status = 'active'
     and mapping.revoked_at is null
     and exists (
       select 1 from public.verification_cases verification
        where verification.user_id = guardian.id
          and verification.verification_type = 'identity'
          and verification.status = 'verified'
          and (verification.expires_at is null or verification.expires_at > now())
     )
     and exists (
       select 1 from public.verification_cases verification
        where verification.user_id = guardian.id
          and verification.verification_type = 'age'
          and verification.status = 'verified'
          and (verification.expires_at is null or verification.expires_at > now())
     )
   limit 1;
  return account;
end;
$$;
revoke all on function private.stripe_connected_account_for_teen(uuid,text) from public, anon, authenticated;
grant execute on function private.stripe_connected_account_for_teen(uuid,text) to service_role;

-- Settlement and tip transfer preparation now resolve the teen's approved
-- recipient mapping instead of looking for a teen-owned Stripe account.
create or replace function public.stripe_server_prepare_settlement_transfer_v1(
  p_payment_intent_id uuid, p_environment text, p_eligibility_path text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  payment private.stripe_job_payment_intents%rowtype;
  settlement private.stripe_job_settlements%rowtype;
  account private.stripe_connected_accounts%rowtype;
  transfer private.stripe_job_transfers%rowtype;
begin
  perform private.require_stripe_service_role();
  select * into payment from private.stripe_job_payment_intents
   where id = p_payment_intent_id and environment = p_environment for share;
  if payment.id is null then raise exception 'payment_intent_not_found'; end if;
  if payment.normalized_state <> 'SUCCEEDED' then raise exception 'provider_confirmed_funding_required'; end if;
  select * into settlement from private.stripe_job_settlements where payment_intent_id = payment.id;
  if settlement.id is null then raise exception 'finalized_settlement_required'; end if;
  if settlement.compensated_base_cents <= 0 then raise exception 'positive_compensation_required'; end if;

  account := private.stripe_connected_account_for_teen(payment.teen_id, p_environment);
  if account.id is null or account.onboarding_status <> 'complete'
     or not account.details_submitted or not account.payouts_enabled
     or account.transfers_capability_status <> 'active'
     or account.requirements_status <> 'satisfied'
  then raise exception 'connected_account_not_ready'; end if;

  select * into transfer from private.stripe_job_transfers
   where payment_intent_id = payment.id for update;
  if transfer.id is not null then
    return jsonb_build_object('ok', true, 'existing', true,
      'transfer_record_id', transfer.id, 'provider_transfer_id', transfer.provider_transfer_id,
      'status', transfer.status, 'amount_cents', transfer.amount_cents,
      'currency_code', transfer.currency_code,
      'provider_connected_account_id', account.provider_account_id,
      'provider_source_charge_id', transfer.provider_source_charge_id,
      'transfer_group', payment.transfer_group, 'idempotency_key', transfer.idempotency_key);
  end if;

  insert into private.stripe_job_transfers(
    payment_intent_id, connected_account_id, environment, amount_cents,
    currency_code, provider_source_charge_id, idempotency_key, eligibility_path, status
  ) values (
    payment.id, account.id, p_environment, settlement.compensated_base_cents,
    payment.currency_code, payment.provider_charge_id,
    p_environment || ':settlement-transfer:' || settlement.id::text,
    p_eligibility_path, 'pending'
  ) returning * into transfer;

  return jsonb_build_object('ok', true, 'existing', false,
    'transfer_record_id', transfer.id, 'amount_cents', transfer.amount_cents,
    'currency_code', transfer.currency_code,
    'provider_connected_account_id', account.provider_account_id,
    'provider_source_charge_id', transfer.provider_source_charge_id,
    'transfer_group', payment.transfer_group, 'idempotency_key', transfer.idempotency_key);
end;
$$;

create or replace function public.stripe_server_prepare_tip_transfer_v1(
  p_tip_attempt_id uuid, p_environment text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  tip private.stripe_tip_attempts%rowtype;
  account private.stripe_connected_accounts%rowtype;
  transfer private.stripe_tip_transfers%rowtype;
begin
  perform private.require_stripe_service_role();
  select * into tip from private.stripe_tip_attempts
   where id = p_tip_attempt_id and environment = p_environment for share;
  if tip.id is null then raise exception 'tip_attempt_not_found'; end if;
  if tip.normalized_state <> 'SUCCEEDED' then raise exception 'tip_provider_confirmation_required'; end if;
  account := private.stripe_connected_account_for_teen(tip.worker_id, p_environment);
  if account.id is null or account.onboarding_status <> 'complete'
     or not account.payouts_enabled or account.transfers_capability_status <> 'active'
     or account.requirements_status <> 'satisfied'
  then raise exception 'connected_account_not_ready'; end if;
  select * into transfer from private.stripe_tip_transfers
   where tip_attempt_id = tip.id for update;
  if transfer.id is not null then
    return jsonb_build_object('ok', true, 'existing', true,
      'tip_transfer_id', transfer.id, 'provider_transfer_id', transfer.provider_transfer_id,
      'status', transfer.status);
  end if;
  insert into private.stripe_tip_transfers(
    tip_attempt_id, connected_account_id, environment, amount_cents,
    currency_code, idempotency_key
  ) values (
    tip.id, account.id, p_environment, tip.teen_amount_cents, tip.currency_code,
    p_environment || ':tip-transfer:' || tip.id::text
  ) returning * into transfer;
  return jsonb_build_object('ok', true, 'existing', false,
    'tip_transfer_id', transfer.id, 'amount_cents', transfer.amount_cents,
    'currency_code', transfer.currency_code,
    'provider_connected_account_id', account.provider_account_id,
    'provider_source_charge_id', null, 'idempotency_key', transfer.idempotency_key);
end;
$$;

revoke all on function public.stripe_server_prepare_settlement_transfer_v1(uuid,text,text)
  from public, anon, authenticated;
revoke all on function public.stripe_server_prepare_tip_transfer_v1(uuid,text)
  from public, anon, authenticated;
grant execute on function public.stripe_server_prepare_settlement_transfer_v1(uuid,text,text)
  to service_role;
grant execute on function public.stripe_server_prepare_tip_transfer_v1(uuid,text)
  to service_role;

create or replace function public.stripe_server_prepare_transfer(
  p_contract_id uuid, p_environment text, p_eligibility_path text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  control private.stripe_runtime_controls%rowtype;
  contract public.job_contracts%rowtype;
  payment private.stripe_job_payment_intents%rowtype;
  account private.stripe_connected_accounts%rowtype;
  existing private.stripe_job_transfers%rowtype;
  active_dispute boolean;
  active_nonpayment_dispute boolean;
  idem text;
begin
  perform private.require_stripe_service_role();
  select * into control from private.stripe_runtime_controls where singleton for share;
  if p_environment <> private.stripe_environment_for_mode(control.mode) then raise exception 'stripe_environment_mismatch'; end if;
  if not control.stripe_transfers_enabled or not control.payouts_approved then raise exception 'stripe_transfers_disabled'; end if;
  if p_environment = 'live' and (not control.stripe_live_mode_enabled or not control.live_owner_approved) then raise exception 'stripe_live_disabled'; end if;
  if p_eligibility_path not in ('mutual_completion_confirmed', 'completion_confirmed_after_review', 'completion_without_code_approved', 'partial_completion_approved', 'authorized_safety_exit_payment') then raise exception 'invalid_transfer_eligibility_path'; end if;
  select * into contract from public.job_contracts where id = p_contract_id for share;
  if contract.id is null or contract.status <> 'completed' then raise exception 'completed_contract_required'; end if;
  select * into payment from private.stripe_job_payment_intents
    where contract_id = contract.id and environment = p_environment order by created_at desc limit 1 for update;
  if payment.id is null or payment.status <> 'funded' or payment.provider_charge_id is null then raise exception 'funded_payment_required'; end if;

  account := private.stripe_connected_account_for_teen(contract.teen_id, p_environment);
  if account.id is null or not account.payouts_enabled
     or account.transfers_capability_status <> 'active'
     or account.onboarding_status <> 'complete'
     or account.requirements_status <> 'satisfied'
  then raise exception 'eligible_guardian_connected_account_required'; end if;

  select exists(select 1 from private.stripe_job_disputes dispute
    where dispute.payment_intent_id = payment.id and dispute.status not in ('won', 'closed'))
    into active_dispute;
  select exists(select 1 from public.payment_disputes dispute
    where dispute.contract_id = contract.id and dispute.status not in ('resolved', 'closed', 'dismissed'))
    into active_nonpayment_dispute;
  if active_dispute or active_nonpayment_dispute then raise exception 'active_dispute_blocks_transfer'; end if;
  if exists(select 1 from private.stripe_job_refunds refund
    where refund.payment_intent_id = payment.id and refund.status = 'succeeded')
  then raise exception 'refund_blocks_transfer'; end if;

  select * into existing from private.stripe_job_transfers where payment_intent_id = payment.id;
  idem := p_environment || ':job:' || contract.id::text || ':transfer:1';
  return jsonb_build_object(
    'ok', true, 'existing', existing.id is not null, 'transfer_record_id', existing.id,
    'provider_transfer_id', existing.provider_transfer_id,
    'payment_record_id', payment.id, 'provider_source_charge_id', payment.provider_charge_id,
    'provider_connected_account_id', account.provider_account_id,
    'guardian_user_id', account.user_id, 'teen_user_id', contract.teen_id,
    'amount_cents', payment.earnings_amount_cents, 'currency_code', payment.currency_code,
    'transfer_group', payment.transfer_group, 'idempotency_key', idem,
    'eligibility_path', p_eligibility_path
  );
end;
$$;

revoke all on function public.stripe_server_prepare_transfer(uuid,text,text)
  from public, anon, authenticated;
grant execute on function public.stripe_server_prepare_transfer(uuid,text,text)
  to service_role;

-- Teen-facing status is deliberately read-only and omits guardian KYC/bank data.
create or replace function public.get_my_stripe_recipient_status()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  teen_id uuid := auth.uid();
  v_environment text;
  authorization private.stripe_guardian_payment_authorizations%rowtype;
  mapping private.stripe_guardian_recipient_mappings%rowtype;
  account private.stripe_connected_accounts%rowtype;
begin
  if teen_id is null then raise exception 'authentication_required' using errcode = '42501'; end if;
  if not exists (select 1 from public.profiles where id = teen_id and role = 'teen') then
    raise exception 'teen_account_required' using errcode = '42501';
  end if;
  select private.stripe_environment_for_mode(mode) into v_environment
    from private.stripe_runtime_controls where singleton;
  select * into authorization from private.stripe_guardian_payment_authorizations
   where teen_user_id = teen_id and private.stripe_guardian_payment_authorizations.environment = v_environment
   order by created_at desc limit 1;
  select * into mapping from private.stripe_guardian_recipient_mappings
   where teen_user_id = teen_id and private.stripe_guardian_recipient_mappings.environment = v_environment and status = 'active'
     and revoked_at is null;
  if mapping.id is not null then
    select * into account from private.stripe_connected_accounts
     where id = mapping.connected_account_id and user_id = mapping.guardian_user_id
       and environment = mapping.environment;
  end if;
  return jsonb_build_object(
    'status', case
      when mapping.id is not null and account.id is not null and not exists (
        select 1 from public.profiles guardian
         where guardian.id = mapping.guardian_user_id
           and guardian.role = 'guardian' and guardian.account_status = 'active'
           and guardian.verification_status = 'approved'
           and guardian.date_of_birth <= (current_date - interval '18 years')::date
           and exists (
             select 1 from public.verification_cases verification
              where verification.user_id = guardian.id
                and verification.verification_type = 'identity'
                and verification.status = 'verified'
                and (verification.expires_at is null or verification.expires_at > now())
           )
           and exists (
             select 1 from public.verification_cases verification
              where verification.user_id = guardian.id
                and verification.verification_type = 'age'
                and verification.status = 'verified'
                and (verification.expires_at is null or verification.expires_at > now())
           )
      ) then 'review_required'
      when mapping.id is not null and account.id is not null then account.onboarding_status
      when authorization.status = 'teen_requested' then 'guardian_consent_pending'
      when authorization.status = 'revoked' then 'revoked'
      when authorization.status = 'review_required' then 'review_required'
      else 'not_started' end,
    'payment_authorization_status', authorization.status,
    'authorization_id', authorization.id,
    'guardian_consent_pending', authorization.status = 'teen_requested',
    'recipient_ready', coalesce(
      account.onboarding_status = 'complete'
      and account.details_submitted
      and account.payouts_enabled
      and account.transfers_capability_status = 'active'
      and account.requirements_status = 'satisfied'
      and exists (
        select 1 from public.profiles guardian
         where guardian.id = mapping.guardian_user_id
           and guardian.role = 'guardian' and guardian.account_status = 'active'
           and guardian.verification_status = 'approved'
           and guardian.date_of_birth <= (current_date - interval '18 years')::date
           and exists (
             select 1 from public.verification_cases verification
              where verification.user_id = guardian.id
                and verification.verification_type = 'identity'
                and verification.status = 'verified'
                and (verification.expires_at is null or verification.expires_at > now())
           )
           and exists (
             select 1 from public.verification_cases verification
              where verification.user_id = guardian.id
                and verification.verification_type = 'age'
                and verification.status = 'verified'
                and (verification.expires_at is null or verification.expires_at > now())
           )
      )
      and exists (
        select 1 from public.profiles teen
         where teen.id = mapping.teen_user_id
           and teen.role = 'teen' and teen.account_status = 'active'
           and teen.date_of_birth > (current_date - interval '18 years')::date
           and teen.date_of_birth <= (current_date - interval '13 years')::date
      ), false
    ),
    'provider', 'stripe'
  );
end;
$$;

create or replace function public.get_my_pending_stripe_guardian_payment_setups()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare guardian_id uuid := auth.uid(); result jsonb;
begin
  if guardian_id is null then raise exception 'authentication_required' using errcode = '42501'; end if;
  if not exists (
    select 1 from public.profiles
     where id = guardian_id and role = 'guardian' and account_status = 'active'
       and verification_status = 'approved'
       and date_of_birth is not null
       and date_of_birth <= (current_date - interval '18 years')::date
  ) or not exists (
    select 1 from public.verification_cases verification
     where verification.user_id = guardian_id
       and verification.verification_type = 'identity'
       and verification.status = 'verified'
       and (verification.expires_at is null or verification.expires_at > now())
  ) or not exists (
    select 1 from public.verification_cases verification
     where verification.user_id = guardian_id
       and verification.verification_type = 'age'
       and verification.status = 'verified'
       and (verification.expires_at is null or verification.expires_at > now())
  ) then raise exception 'verified_adult_guardian_required' using errcode = '42501'; end if;

  select coalesce(jsonb_agg(jsonb_build_object(
    'authorization_id', authorization.id,
    'teen_user_id', teen.id,
    'teen_display_name', coalesce(nullif(btrim(teen.display_name), ''), 'MORT teen'),
    'consent_version', authorization.consent_version,
    'needs_consent', authorization.status = 'teen_requested',
    'recipient_ready', exists (
      select 1
        from private.stripe_guardian_recipient_mappings mapping
        join private.stripe_connected_accounts connected
          on connected.id = mapping.connected_account_id
         and connected.user_id = guardian_id
         and connected.environment = mapping.environment
       where mapping.authorization_id = authorization.id
         and mapping.status = 'active'
         and mapping.revoked_at is null
         and connected.onboarding_status = 'complete'
         and connected.details_submitted
         and connected.payouts_enabled
         and connected.transfers_capability_status = 'active'
         and connected.requirements_status = 'satisfied'
    ),
    'requested_at', authorization.teen_requested_at
  ) order by authorization.teen_requested_at), '[]'::jsonb)
  into result
  from private.stripe_guardian_payment_authorizations authorization
  join public.profiles teen on teen.id = authorization.teen_user_id
  join public.guardian_links link
    on link.id = authorization.guardian_link_id
   and link.teen_user_id = authorization.teen_user_id
   and link.guardian_user_id = guardian_id
   and link.status = 'active'
   and link.teen_consent_at is not null
   and link.guardian_consent_at is not null
  where authorization.guardian_user_id = guardian_id
    and authorization.status in ('teen_requested','active')
    and authorization.revoked_at is null
    and authorization.environment = (
      select private.stripe_environment_for_mode(mode)
      from private.stripe_runtime_controls where singleton
    );
  return jsonb_build_object('ok', true, 'pending', result);
end;
$$;

revoke all on function public.get_my_stripe_recipient_status() from public, anon;
revoke all on function public.get_my_pending_stripe_guardian_payment_setups() from public, anon;
grant execute on function public.get_my_stripe_recipient_status() to authenticated;
grant execute on function public.get_my_pending_stripe_guardian_payment_setups() to authenticated;

create or replace function public.get_my_stripe_guardian_payment_setup_options()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare result jsonb;
begin
  if auth.uid() is null then raise exception 'authentication_required' using errcode = '42501'; end if;
  if not exists (select 1 from public.profiles where id = auth.uid() and role = 'teen' and account_status = 'active') then
    raise exception 'teen_account_required' using errcode = '42501';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object(
    'guardian_link_id', link.id,
    'guardian_user_id', link.guardian_user_id,
    'guardian_display_name', coalesce(nullif(btrim(guardian.display_name), ''), 'Guardian')
  ) order by link.created_at), '[]'::jsonb)
  into result
  from public.guardian_links link
  join public.profiles guardian on guardian.id = link.guardian_user_id
  where link.teen_user_id = auth.uid()
    and link.status = 'active'
    and link.teen_consent_at is not null
    and link.guardian_consent_at is not null
    and guardian.role = 'guardian'
    and guardian.account_status = 'active';
  return jsonb_build_object('ok', true, 'guardians', result);
end;
$$;
revoke all on function public.get_my_stripe_guardian_payment_setup_options() from public, anon;
grant execute on function public.get_my_stripe_guardian_payment_setup_options() to authenticated;


-- Funding quotes must evaluate the currently authorized guardian-owned account.
create or replace function public.stripe_server_create_job_funding_quote_v1(
  p_payer_id uuid,
  p_contract_id uuid,
  p_request_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_now timestamptz := clock_timestamp();
  v_control private.stripe_runtime_controls%rowtype;
  v_environment text;
  v_contract public.job_contracts%rowtype;
  v_job public.jobs%rowtype;
  v_obligation public.job_payment_obligations%rowtype;
  v_payer public.profiles%rowtype;
  v_worker public.profiles%rowtype;
  v_fee_policy private.stripe_financial_policy_versions%rowtype;
  v_fair record;
  v_account private.stripe_connected_accounts%rowtype;
  v_readiness text;
  v_fee integer;
  v_request_hash text;
  v_existing private.stripe_job_funding_quotes%rowtype;
  v_quote private.stripe_job_funding_quotes%rowtype;
  v_quote_id uuid := gen_random_uuid();
  v_superseded_id uuid;
begin
  perform private.require_stripe_service_role();
  if p_payer_id is null or p_contract_id is null or p_request_id is null then
    raise exception 'funding_quote_identifiers_required';
  end if;
  select * into v_control from private.stripe_runtime_controls where singleton for share;
  v_environment := private.stripe_environment_for_mode(v_control.mode);
  if v_environment is null then raise exception 'stripe_mode_disabled'; end if;
  if not v_control.stripe_payments_enabled or not v_control.stripe_job_funding_enabled then
    raise exception 'stripe_job_funding_disabled';
  end if;
  if v_environment = 'live' and (
    not v_control.stripe_live_mode_enabled or not v_control.live_owner_approved
  ) then
    raise exception 'stripe_live_disabled';
  end if;

  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
    v_environment || ':' || p_payer_id::text || ':' || p_contract_id::text, 0
  ));
  v_request_hash := encode(extensions.digest(
    convert_to(jsonb_build_object('contract_id', p_contract_id)::text, 'utf8'), 'sha256'
  ), 'hex');
  select * into v_existing
  from private.stripe_job_funding_quotes
  where environment = v_environment and payer_id = p_payer_id and request_id = p_request_id;
  if v_existing.id is not null then
    if v_existing.request_payload_sha256 <> v_request_hash then
      raise exception 'funding_quote_request_conflict';
    end if;
    return private.job_funding_quote_dto_v1(v_existing) || jsonb_build_object('idempotent', true);
  end if;

  select * into v_contract from public.job_contracts where id = p_contract_id for share;
  if v_contract.id is null or v_contract.adult_id is null or v_contract.adult_id <> p_payer_id then
    raise exception 'adult_contract_party_required' using errcode = '42501';
  end if;
  if v_contract.status <> 'active' or v_contract.active_version_id is null then
    raise exception 'active_contract_required';
  end if;
  select * into v_job from public.jobs where id = v_contract.job_id for share;
  if v_job.id is null or v_job.poster_id <> p_payer_id then
    raise exception 'fundable_job_required';
  end if;
  select * into v_payer from public.profiles where id = v_contract.adult_id;
  select * into v_worker from public.profiles where id = v_contract.teen_id;
  if v_payer.id is null or v_worker.id is null
     or v_payer.role <> 'adult' or v_worker.role <> 'teen'
     or v_payer.account_status <> 'active' or v_worker.account_status <> 'active' then
    raise exception 'eligible_contract_parties_required';
  end if;
  if v_environment = 'test' and (not v_payer.is_test_account or not v_worker.is_test_account) then
    raise exception 'sandbox_test_contract_required';
  end if;
  select * into v_obligation
  from public.job_payment_obligations
  where contract_id = v_contract.id
    and contract_version_id = v_contract.active_version_id
  for share;
  if v_obligation.id is null or v_obligation.amount_cents <= 0
     or v_obligation.obligated_poster_id <> p_payer_id
     or v_obligation.worker_id <> v_contract.teen_id then
    raise exception 'fundable_obligation_required';
  end if;
  if v_obligation.currency_code <> v_control.currency_code then
    raise exception 'funding_quote_currency_mismatch';
  end if;

  select * into v_fee_policy
  from private.resolve_financial_policy_v1(
    v_environment, 'service_fee', v_obligation.currency_code, 'global', v_now
  );
  if v_fee_policy.id is null then raise exception 'service_fee_policy_missing'; end if;
  select * into v_fair
  from private.evaluate_fair_pay_v1(
    v_obligation.amount_cents, v_environment, v_obligation.currency_code,
    v_job.category, v_now
  );
  if not v_fair.may_continue then raise exception 'fair_pay_rejected'; end if;

  v_fee := private.calculate_mort_service_fee_v1(v_obligation.amount_cents, v_fee_policy.id);
  if v_obligation.amount_cents + v_fee > 100000000 then
    raise exception 'payment_amount_limit_exceeded';
  end if;

  v_account := private.stripe_connected_account_for_teen(v_contract.teen_id, v_environment);
  v_readiness := case
    when v_account.id is null then 'NOT_STARTED'
    when v_account.onboarding_status in ('restricted', 'disconnected')
      or v_account.requirements_status = 'restricted' then 'RESTRICTED'
    when v_account.onboarding_status = 'action_required'
      or v_account.requirements_status in ('currently_due', 'past_due') then 'ACTION_REQUIRED'
    when v_account.onboarding_status = 'complete'
      and v_account.details_submitted and v_account.payouts_enabled
      and v_account.transfers_capability_status = 'active'
      and v_account.requirements_status = 'satisfied'
      and v_account.guardian_requirement_status = 'provider_managed_satisfied'
      then 'READY_FOR_TRANSFER'
    else 'PENDING'
  end;

  update private.stripe_job_funding_quotes
  set state = 'EXPIRED', expired_at = v_now
  where environment = v_environment
    and payer_id = p_payer_id
    and contract_version_id = v_contract.active_version_id
    and state = 'ACTIVE'
    and expires_at <= v_now;

  update private.stripe_job_funding_quotes
  set state = 'SUPERSEDED', superseded_at = v_now
  where environment = v_environment
    and payer_id = p_payer_id
    and contract_version_id = v_contract.active_version_id
    and state = 'ACTIVE'
  returning id into v_superseded_id;

  insert into private.stripe_job_funding_quotes (
    id, environment, payer_id, worker_id, job_id, contract_id,
    contract_version_id, obligation_id, base_pay_cents, service_fee_cents,
    authoritative_total_cents, currency_code, financial_policy_version_id,
    fair_pay_policy_version_id, fair_pay_decision, connected_account_id,
    connected_account_readiness, payment_eligibility, provider_availability,
    request_id, request_payload_sha256, state, created_at, expires_at
  ) values (
    v_quote_id, v_environment, p_payer_id, v_contract.teen_id, v_contract.job_id,
    v_contract.id, v_contract.active_version_id, v_obligation.id,
    v_obligation.amount_cents, v_fee, v_obligation.amount_cents + v_fee,
    v_obligation.currency_code, v_fee_policy.id, v_fair.policy_version_id,
    v_fair.decision, v_account.id, v_readiness,
    v_readiness = 'READY_FOR_TRANSFER', 'NOT_CHECKED', p_request_id,
    v_request_hash, 'ACTIVE', v_now,
    v_now + pg_catalog.make_interval(secs => v_fee_policy.quote_ttl_seconds)
  ) returning * into v_quote;

  if v_superseded_id is not null then
    update private.stripe_job_funding_quotes
    set superseded_by_quote_id = v_quote.id
    where id = v_superseded_id;
  end if;
  return private.job_funding_quote_dto_v1(v_quote) || jsonb_build_object('idempotent', false);
end;
$$;

-- Financial operations require an active teen-to-guardian mapping before an
-- execution claim is issued.
create or replace function public.stripe_server_load_resolution_for_execution(
  p_actor_id uuid,
  p_resolution_id uuid,
  p_environment text,
  p_request_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_control private.stripe_runtime_controls%rowtype;
  v_resolution private.stripe_payment_resolutions%rowtype;
  v_payment private.stripe_job_payment_intents%rowtype;
  v_account private.stripe_connected_accounts%rowtype;
begin
  perform private.require_stripe_service_role();
  if not private.has_stripe_financial_role(p_actor_id, array['payment_operations']) then raise exception 'payment_operations_role_required'; end if;
  select * into v_control from private.stripe_runtime_controls where singleton for share;
  if p_environment <> private.stripe_environment_for_mode(v_control.mode) or p_environment <> 'test' then raise exception 'stripe_live_disabled'; end if;
  if not v_control.stripe_transfers_enabled or not v_control.payouts_approved then raise exception 'stripe_transfers_disabled'; end if;
  select * into v_resolution from private.stripe_payment_resolutions where id = p_resolution_id and environment = p_environment for update;
  if v_resolution.id is null then raise exception 'payment_resolution_not_found'; end if;
  if v_resolution.reviewer_id = p_actor_id then raise exception 'reviewer_financial_operator_separation_required'; end if;
  if v_resolution.status = 'completed' then
    return jsonb_build_object('ok', true, 'replayed', true, 'resolution_id', v_resolution.id, 'status', v_resolution.status);
  end if;
  if v_resolution.status not in ('reviewed_pending_financial_execution', 'financial_execution_started', 'provider_processing') then raise exception 'payment_resolution_not_executable'; end if;
  if v_resolution.execution_request_id is not null and v_resolution.execution_request_id <> p_request_id then raise exception 'resolution_execution_already_claimed'; end if;
  if v_resolution.refund_amount_cents > 0 and not v_control.stripe_refunds_enabled then raise exception 'stripe_refunds_disabled'; end if;
  if v_resolution.dispute_id is not null and exists (
    select 1 from public.payment_disputes dispute where dispute.id = v_resolution.dispute_id and dispute.status not in ('resolved_payment_recommended', 'resolved_partial_payment_recommended')
  ) then raise exception 'resolution_changed_or_reopened'; end if;
  select * into v_payment from private.stripe_job_payment_intents where id = v_resolution.payment_intent_id for update;
  if v_payment.status not in ('funded', 'disputed', 'transfer_pending') then raise exception 'payment_state_blocks_resolution'; end if;
  v_account := private.stripe_connected_account_for_teen(v_payment.teen_id, p_environment);
  if v_account.id is not null and (
    v_account.onboarding_status <> 'complete' or not v_account.payouts_enabled
    or v_account.transfers_capability_status <> 'active'
    or v_account.requirements_status <> 'satisfied'
  ) then v_account := null; end if;
  if v_account.id is null then raise exception 'eligible_connected_account_required'; end if;
  update private.stripe_payment_resolutions set
    status = 'financial_execution_started', financial_operator_id = p_actor_id,
    execution_request_id = p_request_id, updated_at = now()
  where id = v_resolution.id returning * into v_resolution;
  insert into private.stripe_financial_audit_events(actor_id, environment, event_type, subject_type, subject_id, safe_reason_code, field_names)
  values (p_actor_id, p_environment, 'resolution_execution_claimed', 'stripe_payment_resolution', v_resolution.id, 'server_resolution_loaded', array['financial_operator_id', 'execution_request_id']);
  return jsonb_build_object(
    'ok', true, 'replayed', false, 'resolution_id', v_resolution.id,
    'transfer_amount_cents', v_resolution.transfer_amount_cents,
    'refund_amount_cents', v_resolution.refund_amount_cents,
    'currency_code', v_resolution.currency_code,
    'provider_connected_account_id', v_account.provider_account_id,
    'provider_source_charge_id', v_payment.provider_charge_id,
    'provider_payment_intent_id', v_payment.provider_payment_intent_id,
    'transfer_idempotency_key', v_resolution.transfer_idempotency_key,
    'refund_idempotency_key', v_resolution.refund_idempotency_key
  );
end;
$$;

-- Provider results must remain reconcilable against the historical destination
-- even if a guardian revokes authorization after a transfer has already started.
create or replace function public.stripe_server_record_resolution_result(
  p_resolution_id uuid,
  p_environment text,
  p_provider_transfer_id text,
  p_provider_refund_id text,
  p_provider_status text,
  p_safe_failure_code text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_resolution private.stripe_payment_resolutions%rowtype;
  v_payment private.stripe_job_payment_intents%rowtype;
  v_account private.stripe_connected_accounts%rowtype;
  v_status text;
begin
  perform private.require_stripe_service_role();
  select * into v_resolution from private.stripe_payment_resolutions where id = p_resolution_id and environment = p_environment for update;
  if v_resolution.id is null then raise exception 'payment_resolution_not_found'; end if;
  if v_resolution.status = 'completed' then return jsonb_build_object('ok', true, 'replayed', true, 'status', v_resolution.status); end if;
  if v_resolution.status not in ('financial_execution_started', 'provider_processing') then raise exception 'resolution_execution_not_claimed'; end if;
  select * into v_payment from private.stripe_job_payment_intents where id = v_resolution.payment_intent_id for update;
  -- Keep historical mapping lookup so a transfer already executed at Stripe
  -- can still be reconciled if guardian authorization was revoked mid-flight.
  select connected.* into v_account
    from private.stripe_guardian_recipient_mappings mapping
    join private.stripe_connected_accounts connected
      on connected.id = mapping.connected_account_id
     and connected.user_id = mapping.guardian_user_id
     and connected.environment = mapping.environment
   where mapping.teen_user_id = v_payment.teen_id
     and mapping.environment = p_environment
   order by mapping.created_at desc
   limit 1;
  if v_resolution.transfer_amount_cents > 0 and p_provider_transfer_id !~ '^tr_[A-Za-z0-9]+$' then raise exception 'provider_transfer_reference_required'; end if;
  if v_resolution.refund_amount_cents > 0 and p_provider_refund_id !~ '^re_[A-Za-z0-9]+$' then raise exception 'provider_refund_reference_required'; end if;
  v_status := case p_provider_status when 'succeeded' then 'completed' when 'processing' then 'provider_processing' else 'failed' end;
  if p_provider_status = 'succeeded' and v_resolution.transfer_amount_cents > 0 then
    if v_account.id is null then raise exception 'guardian_destination_reconciliation_required'; end if;
    insert into private.stripe_job_transfers(
      payment_intent_id, connected_account_id, environment, amount_cents, currency_code,
      provider_transfer_id, provider_source_charge_id, idempotency_key, eligibility_path, status, transferred_at
    ) values (
      v_payment.id, v_account.id, p_environment, v_resolution.transfer_amount_cents, v_resolution.currency_code,
      p_provider_transfer_id, v_payment.provider_charge_id, v_resolution.transfer_idempotency_key,
      v_resolution.eligibility_path, 'paid', now()
    ) on conflict (payment_intent_id) do update set
      provider_transfer_id = coalesce(private.stripe_job_transfers.provider_transfer_id, excluded.provider_transfer_id),
      status = 'paid', transferred_at = coalesce(private.stripe_job_transfers.transferred_at, now()), updated_at = now();
  end if;
  if p_provider_status = 'succeeded' and v_resolution.refund_amount_cents > 0 then
    insert into private.stripe_job_refunds(payment_intent_id, requested_by, environment, amount_cents, provider_refund_id, idempotency_key, reason_code, status)
    values (v_payment.id, v_resolution.financial_operator_id, p_environment, v_resolution.refund_amount_cents, p_provider_refund_id, v_resolution.refund_idempotency_key, 'reviewed_partial_resolution', 'succeeded')
    on conflict (environment, idempotency_key) do update set provider_refund_id = excluded.provider_refund_id, status = 'succeeded', updated_at = now();
  end if;
  update private.stripe_payment_resolutions set
    status = v_status, provider_transfer_id = p_provider_transfer_id,
    provider_refund_id = p_provider_refund_id, safe_failure_code = left(p_safe_failure_code, 120),
    executed_at = case when v_status = 'completed' then now() else executed_at end, updated_at = now()
  where id = v_resolution.id returning * into v_resolution;
  if v_status = 'completed' then
    update private.stripe_job_payment_intents set status = case when v_resolution.refund_amount_cents > 0 then 'partially_refunded' else 'transferred' end, updated_at = now() where id = v_payment.id;
    update public.job_contracts set status = 'completed', closed_at = now() where id = v_resolution.contract_id;
    update public.applications set status = 'completed', updated_at = now() where id = (select application_id from public.job_contracts where id = v_resolution.contract_id);
    update public.jobs set status = 'closed', updated_at = now() where id = (select job_id from public.job_contracts where id = v_resolution.contract_id);
    update public.job_arrival_handshakes set execution_state = 'completed', updated_at = now() where application_id = (select application_id from public.job_contracts where id = v_resolution.contract_id);
    update public.job_payment_obligations set status = 'due', became_due_at = coalesce(became_due_at, now()) where id = v_payment.obligation_id and status in ('pending_release', 'disputed');
    if v_resolution.dispute_id is not null then
      insert into public.payment_dispute_timeline(dispute_id, actor_id, event_type, event_summary)
      values (v_resolution.dispute_id, v_resolution.financial_operator_id, 'provider_resolution_completed', 'The approved server resolution completed through the payment provider.');
    end if;
  end if;
  insert into private.stripe_financial_audit_events(actor_id, environment, event_type, subject_type, subject_id, safe_reason_code, field_names)
  values (v_resolution.financial_operator_id, p_environment, 'resolution_provider_result', 'stripe_payment_resolution', v_resolution.id, v_status, array['status', 'provider_transfer_id', 'provider_refund_id']);
  return jsonb_build_object('ok', true, 'replayed', false, 'resolution_id', v_resolution.id, 'status', v_resolution.status);
end;
$$;

revoke all on function public.stripe_server_create_job_funding_quote_v1(uuid,uuid,uuid)
  from public, anon, authenticated;
grant execute on function public.stripe_server_create_job_funding_quote_v1(uuid,uuid,uuid)
  to service_role;
revoke all on function public.stripe_server_load_resolution_for_execution(uuid,uuid,text,uuid)
  from public, anon, authenticated;
grant execute on function public.stripe_server_load_resolution_for_execution(uuid,uuid,text,uuid)
  to service_role;
revoke all on function public.stripe_server_record_resolution_result(uuid,text,text,text,text,text)
  from public, anon, authenticated;
grant execute on function public.stripe_server_record_resolution_result(uuid,text,text,text,text,text)
  to service_role;
),
  status text not null default 'teen_requested'
    check (status in ('teen_requested','active','revoked','review_required')),
  teen_requested_at timestamptz not null default now(),
  guardian_accepted_at timestamptz,
  guardian_accepted_by uuid references auth.users(id) on delete restrict,
  revoked_at timestamptz,
  revoked_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check ((status = 'active') = (guardian_accepted_at is not null and revoked_at is null)),
  unique (teen_user_id, guardian_user_id, environment, consent_version)
);

create unique index stripe_guardian_payment_auth_active_teen_env
  on private.stripe_guardian_payment_authorizations(teen_user_id, environment)
  where status = 'active';

create table private.stripe_guardian_recipient_mappings (
  id uuid primary key default gen_random_uuid(),
  teen_user_id uuid not null references auth.users(id) on delete restrict,
  guardian_user_id uuid not null references auth.users(id) on delete restrict,
  connected_account_id uuid not null references private.stripe_connected_accounts(id) on delete restrict,
  authorization_id uuid not null references private.stripe_guardian_payment_authorizations(id) on delete restrict,
  environment text not null check (environment in ('test','live')),
  status text not null default 'active' check (status in ('active','revoked','review_required')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  revoked_at timestamptz,
  unique (teen_user_id, environment),
  check ((status = 'revoked') = (revoked_at is not null))
);

create index stripe_guardian_recipient_account_idx
  on private.stripe_guardian_recipient_mappings(connected_account_id, environment, status);
create index stripe_guardian_recipient_owner_idx
  on private.stripe_guardian_recipient_mappings(guardian_user_id, environment, status);

alter table private.stripe_guardian_payment_authorizations enable row level security;
alter table private.stripe_guardian_payment_authorizations force row level security;
alter table private.stripe_guardian_recipient_mappings enable row level security;
alter table private.stripe_guardian_recipient_mappings force row level security;

revoke all on private.stripe_guardian_payment_authorizations from public, anon, authenticated;
revoke all on private.stripe_guardian_recipient_mappings from public, anon, authenticated;
grant select, insert, update, delete on private.stripe_guardian_payment_authorizations to service_role;
grant select, insert, update, delete on private.stripe_guardian_recipient_mappings to service_role;

-- A teen must initiate payment-specific setup. An active Guardian Mode link alone
-- is not sufficient authorization to create a Stripe account or receive transfers.
create or replace function public.stripe_server_record_transfer(
  p_contract_id uuid, p_environment text, p_eligibility_path text,
  p_provider_transfer_id text, p_provider_status text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  control private.stripe_runtime_controls%rowtype;
  contract public.job_contracts%rowtype;
  payment private.stripe_job_payment_intents%rowtype;
  account private.stripe_connected_accounts%rowtype;
  transfer private.stripe_job_transfers%rowtype;
  mapped_status text;
  idempotency text;
begin
  perform private.require_stripe_service_role();
  if p_provider_transfer_id is null or p_provider_transfer_id !~ '^tr_[A-Za-z0-9]+$' then
    raise exception 'provider_transfer_reference_required';
  end if;
  select * into control from private.stripe_runtime_controls where singleton for share;
  if p_environment <> private.stripe_environment_for_mode(control.mode) then
    raise exception 'stripe_environment_mismatch';
  end if;
  if not control.stripe_transfers_enabled or not control.payouts_approved then
    raise exception 'stripe_transfers_disabled';
  end if;
  if p_environment = 'live' and (
    not control.stripe_live_mode_enabled or not control.live_owner_approved
  ) then raise exception 'stripe_live_disabled'; end if;

  select * into contract from public.job_contracts where id = p_contract_id for share;
  if contract.id is null then raise exception 'contract_not_found'; end if;
  select * into payment from private.stripe_job_payment_intents
   where contract_id = contract.id and environment = p_environment
   order by created_at desc limit 1 for update;
  if payment.id is null then raise exception 'payment_intent_not_found'; end if;

  -- Historical mapping is used only to reconcile the exact provider transfer.
  select connected.* into account
    from private.stripe_guardian_recipient_mappings mapping
    join private.stripe_connected_accounts connected
      on connected.id = mapping.connected_account_id
     and connected.user_id = mapping.guardian_user_id
     and connected.environment = mapping.environment
   where mapping.teen_user_id = contract.teen_id
     and mapping.environment = p_environment
   order by mapping.created_at desc
   limit 1;
  if account.id is null then raise exception 'guardian_destination_reconciliation_required'; end if;

  if p_eligibility_path not in ('mutual_completion_confirmed', 'completion_confirmed_after_review', 'completion_without_code_approved', 'partial_completion_approved', 'authorized_safety_exit_payment') then
    raise exception 'invalid_transfer_eligibility_path';
  end if;
  mapped_status := case p_provider_status
    when 'paid' then 'paid'
    when 'failed' then 'failed'
    else 'created'
  end;
  idempotency := p_environment || ':job:' || contract.id::text || ':transfer:1';

  insert into private.stripe_job_transfers(
    payment_intent_id, connected_account_id, environment, amount_cents, currency_code,
    provider_transfer_id, provider_source_charge_id, idempotency_key, eligibility_path,
    status, transferred_at
  ) values (
    payment.id, account.id, p_environment, payment.earnings_amount_cents,
    payment.currency_code, p_provider_transfer_id, payment.provider_charge_id,
    idempotency, p_eligibility_path, mapped_status,
    case when mapped_status in ('created','paid') then now() else null end
  )
  on conflict (payment_intent_id) do update set
    provider_transfer_id = excluded.provider_transfer_id,
    status = excluded.status,
    updated_at = now(),
    transferred_at = coalesce(private.stripe_job_transfers.transferred_at, excluded.transferred_at)
  where private.stripe_job_transfers.provider_transfer_id is null
     or private.stripe_job_transfers.provider_transfer_id = excluded.provider_transfer_id
  returning * into transfer;
  if transfer.id is null then raise exception 'stripe_transfer_reference_conflict'; end if;

  update private.stripe_job_payment_intents
     set status = case when mapped_status = 'failed' then 'transfer_failed' else 'transferred' end,
         updated_at = now()
   where id = payment.id;
  return jsonb_build_object('ok', true, 'transfer_record_id', transfer.id, 'status', transfer.status);
end;
$$;

revoke all on function public.stripe_server_record_transfer(uuid,text,text,text,text)
  from public, anon, authenticated;
grant execute on function public.stripe_server_record_transfer(uuid,text,text,text,text)
  to service_role;
),
  status text not null default 'teen_requested'
    check (status in ('teen_requested','active','revoked','review_required')),
  teen_requested_at timestamptz not null default now(),
  guardian_accepted_at timestamptz,
  guardian_accepted_by uuid references auth.users(id) on delete restrict,
  revoked_at timestamptz,
  revoked_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint stripe_guardian_payment_authorization_active_check
    check (status <> 'active' or (guardian_accepted_at is not null and revoked_at is null)),
  constraint stripe_guardian_payment_authorization_revoked_check
    check (status <> 'revoked' or revoked_at is not null),
  unique (teen_user_id, guardian_user_id, environment, consent_version)
);

create unique index stripe_guardian_payment_auth_active_teen_env
  on private.stripe_guardian_payment_authorizations(teen_user_id, environment)
  where status = 'active';

create table private.stripe_guardian_recipient_mappings (
  id uuid primary key default gen_random_uuid(),
  teen_user_id uuid not null references auth.users(id) on delete restrict,
  guardian_user_id uuid not null references auth.users(id) on delete restrict,
  connected_account_id uuid not null references private.stripe_connected_accounts(id) on delete restrict,
  authorization_id uuid not null references private.stripe_guardian_payment_authorizations(id) on delete restrict,
  environment text not null check (environment in ('test','live')),
  status text not null default 'active' check (status in ('active','revoked','review_required')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  revoked_at timestamptz,
  unique (teen_user_id, environment),
  check ((status = 'revoked') = (revoked_at is not null))
);

create index stripe_guardian_recipient_account_idx
  on private.stripe_guardian_recipient_mappings(connected_account_id, environment, status);
create index stripe_guardian_recipient_owner_idx
  on private.stripe_guardian_recipient_mappings(guardian_user_id, environment, status);

alter table private.stripe_guardian_payment_authorizations enable row level security;
alter table private.stripe_guardian_payment_authorizations force row level security;
alter table private.stripe_guardian_recipient_mappings enable row level security;
alter table private.stripe_guardian_recipient_mappings force row level security;

revoke all on private.stripe_guardian_payment_authorizations from public, anon, authenticated;
revoke all on private.stripe_guardian_recipient_mappings from public, anon, authenticated;
grant select, insert, update, delete on private.stripe_guardian_payment_authorizations to service_role;
grant select, insert, update, delete on private.stripe_guardian_recipient_mappings to service_role;

-- A teen must initiate payment-specific setup. An active Guardian Mode link alone
-- is not sufficient authorization to create a Stripe account or receive transfers.
create or replace function public.request_stripe_guardian_payment_setup(
  p_guardian_link_id uuid,
  p_environment text default 'test'
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  teen public.profiles%rowtype;
  link public.guardian_links%rowtype;
  control private.stripe_runtime_controls%rowtype;
  auth_record private.stripe_guardian_payment_authorizations%rowtype;
  consent_version constant text := 'mort_guardian_connect_v2_2026-12-05';
begin
  if auth.uid() is null then raise exception 'authentication_required' using errcode = '42501'; end if;
  select * into teen from public.profiles where id = auth.uid();
  if teen.id is null or teen.role <> 'teen' or teen.account_status <> 'active' then
    raise exception 'eligible_teen_required' using errcode = '42501';
  end if;
  if teen.date_of_birth is null
     or date_part('year', age(current_date, teen.date_of_birth)) < 13
     or date_part('year', age(current_date, teen.date_of_birth)) >= 18 then
    raise exception 'teen_age_required' using errcode = '42501';
  end if;
  select * into link from public.guardian_links
   where id = p_guardian_link_id and teen_user_id = auth.uid()
     and status = 'active' and teen_consent_at is not null and guardian_consent_at is not null;
  if link.id is null then raise exception 'active_mutual_guardian_link_required' using errcode = '42501'; end if;

  select * into control from private.stripe_runtime_controls where singleton;
  if p_environment <> private.stripe_environment_for_mode(control.mode) then
    raise exception 'stripe_environment_mismatch';
  end if;
  if not control.stripe_connected_onboarding_enabled or not control.connected_accounts_approved then
    raise exception 'stripe_connected_onboarding_disabled';
  end if;
  if p_environment = 'live' and (not control.stripe_live_mode_enabled or not control.live_owner_approved) then
    raise exception 'stripe_live_disabled';
  end if;
  if p_environment = 'test' and (control.mode <> 'sandbox' or not control.sandbox_provider_qa_approved) then
    raise exception 'sandbox_provider_qa_not_approved';
  end if;

  insert into private.stripe_guardian_payment_authorizations(
    teen_user_id, guardian_user_id, guardian_link_id, environment, consent_version,
    consent_text_sha256, status, teen_requested_at, updated_at
  ) values (
    auth.uid(), link.guardian_user_id, link.id, p_environment, consent_version,
    encode(extensions.digest(convert_to(
      'I confirm I am the teen legal guardian and at least 18 years old. I authorize MORT to associate the teen marketplace earnings with a Stripe Express connected account opened in my own legal name. I will provide accurate identity and payout details directly to Stripe and accept the applicable Stripe connected account agreement. I understand Stripe pays out to the bank account attached to my guardian-owned connected account; MORT records the teen marketplace earnings separately, and I am responsible for handling the teen funds in accordance with applicable law. MORT may use this account as the recipient destination for eligible transfers for the teen completed marketplace gigs. This authorization is separate from optional Guardian Mode and may be revoked in MORT, which blocks future transfers but does not reverse transfers already sent.',
      'utf8'
    ), 'sha256'), 'hex'),
    'teen_requested', now(), now()
  )
  on conflict (teen_user_id, guardian_user_id, environment, consent_version)
  do update set status = case
      when private.stripe_guardian_payment_authorizations.status = 'revoked' then 'teen_requested'
      else private.stripe_guardian_payment_authorizations.status end,
    teen_requested_at = case
      when private.stripe_guardian_payment_authorizations.status = 'revoked' then now()
      else private.stripe_guardian_payment_authorizations.teen_requested_at end,
    guardian_accepted_at = case
      when private.stripe_guardian_payment_authorizations.status = 'revoked' then null
      else private.stripe_guardian_payment_authorizations.guardian_accepted_at end,
    guardian_accepted_by = case
      when private.stripe_guardian_payment_authorizations.status = 'revoked' then null
      else private.stripe_guardian_payment_authorizations.guardian_accepted_by end,
    revoked_at = null, revoked_by = null, updated_at = now()
  returning * into auth_record;

  insert into private.stripe_financial_audit_events(
    actor_id, environment, event_type, subject_type, subject_id, field_names
  ) values (
    auth.uid(), p_environment, 'guardian_payment_setup_requested',
    'guardian_payment_authorization', auth_record.id, array['status','teen_requested_at']
  );
  return jsonb_build_object('ok', true, 'authorization_id', auth_record.id,
    'status', auth_record.status, 'consent_version', auth_record.consent_version);
end;
$$;

create or replace function public.accept_stripe_guardian_payment_setup(
  p_authorization_id uuid,
  p_consent_version text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  auth_record private.stripe_guardian_payment_authorizations%rowtype;
  guardian public.profiles%rowtype;
  teen public.profiles%rowtype;
  link public.guardian_links%rowtype;
begin
  if auth.uid() is null then raise exception 'authentication_required' using errcode = '42501'; end if;
  select * into auth_record from private.stripe_guardian_payment_authorizations
   where id = p_authorization_id for update;
  if auth_record.id is null then raise exception 'payment_authorization_not_found'; end if;
  if auth_record.guardian_user_id <> auth.uid() then
    raise exception 'guardian_authorization_actor_required' using errcode = '42501';
  end if;
  if auth_record.consent_version <> p_consent_version then raise exception 'consent_version_mismatch'; end if;
  if auth_record.status <> 'teen_requested' or auth_record.guardian_accepted_at is not null then
    raise exception 'payment_authorization_not_pending';
  end if;

  select * into guardian from public.profiles where id = auth.uid();
  select * into teen from public.profiles where id = auth_record.teen_user_id;
  if guardian.id is null or guardian.role <> 'guardian' or guardian.account_status <> 'active' then
    raise exception 'active_guardian_required' using errcode = '42501';
  end if;
  if guardian.date_of_birth is null or guardian.date_of_birth > (current_date - interval '18 years')::date then
    raise exception 'verified_adult_guardian_required' using errcode = '42501';
  end if;
  if guardian.verification_status <> 'approved'
     or not exists (
       select 1 from public.verification_cases verification
        where verification.user_id = guardian.id
          and verification.verification_type = 'identity'
          and verification.status = 'verified'
          and (verification.expires_at is null or verification.expires_at > now())
     )
     or not exists (
       select 1 from public.verification_cases verification
        where verification.user_id = guardian.id
          and verification.verification_type = 'age'
          and verification.status = 'verified'
          and (verification.expires_at is null or verification.expires_at > now())
     ) then
    raise exception 'verified_guardian_identity_required' using errcode = '42501';
  end if;
  if teen.id is null or teen.role <> 'teen' or teen.account_status <> 'active'
     or teen.date_of_birth is null
     or date_part('year', age(current_date, teen.date_of_birth)) < 13
     or date_part('year', age(current_date, teen.date_of_birth)) >= 18 then
    raise exception 'eligible_teen_required';
  end if;
  select * into link from public.guardian_links
   where id = auth_record.guardian_link_id
     and teen_user_id = auth_record.teen_user_id
     and guardian_user_id = auth.uid()
     and status = 'active'
     and teen_consent_at is not null
     and guardian_consent_at is not null;
  if link.id is null then raise exception 'active_mutual_guardian_link_required'; end if;

  update private.stripe_guardian_payment_authorizations
     set status = 'active', guardian_accepted_at = now(),
         guardian_accepted_by = auth.uid(), updated_at = now()
   where id = auth_record.id
   returning * into auth_record;
  insert into private.stripe_financial_audit_events(
    actor_id, environment, event_type, subject_type, subject_id, field_names
  ) values (
    auth.uid(), auth_record.environment, 'guardian_payment_setup_accepted',
    'guardian_payment_authorization', auth_record.id,
    array['status','guardian_accepted_at','guardian_accepted_by','consent_version','consent_text_sha256']
  );
  return jsonb_build_object('ok', true, 'authorization_id', auth_record.id,
    'status', auth_record.status, 'consent_version', auth_record.consent_version);
end;
$$;

create or replace function public.revoke_stripe_guardian_payment_setup(p_authorization_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare auth_record private.stripe_guardian_payment_authorizations%rowtype;
begin
  if auth.uid() is null then raise exception 'authentication_required' using errcode = '42501'; end if;
  select * into auth_record from private.stripe_guardian_payment_authorizations
   where id = p_authorization_id for update;
  if auth_record.id is null then raise exception 'payment_authorization_not_found'; end if;
  if auth.uid() not in (auth_record.teen_user_id, auth_record.guardian_user_id) then
    raise exception 'payment_authorization_party_required' using errcode = '42501';
  end if;
  update private.stripe_guardian_payment_authorizations
     set status = 'revoked', revoked_at = now(), revoked_by = auth.uid(), updated_at = now()
   where id = auth_record.id;
  update private.stripe_guardian_recipient_mappings
     set status = 'revoked', revoked_at = now(), updated_at = now()
   where authorization_id = auth_record.id and status = 'active';
  insert into private.stripe_financial_audit_events(
    actor_id, environment, event_type, subject_type, subject_id, field_names
  ) values (
    auth.uid(), auth_record.environment, 'guardian_payment_setup_revoked',
    'guardian_payment_authorization', auth_record.id, array['status','revoked_at','revoked_by']
  );
  return jsonb_build_object('ok', true, 'status', 'revoked');
end;
$$;

revoke all on function public.request_stripe_guardian_payment_setup(uuid,text) from public, anon;
revoke all on function public.accept_stripe_guardian_payment_setup(uuid,text) from public, anon;
revoke all on function public.revoke_stripe_guardian_payment_setup(uuid) from public, anon;
grant execute on function public.request_stripe_guardian_payment_setup(uuid,text) to authenticated;
grant execute on function public.accept_stripe_guardian_payment_setup(uuid,text) to authenticated;
grant execute on function public.revoke_stripe_guardian_payment_setup(uuid) to authenticated;

-- Service-only preparation. Stripe account owner is the guardian; the teen ID
-- is only a marketplace beneficiary mapping and never a Stripe legal identity.
create or replace function public.stripe_server_prepare_guardian_connected_account(
  p_guardian_user_id uuid, p_teen_user_id uuid, p_environment text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  guardian public.profiles%rowtype;
  teen public.profiles%rowtype;
  link public.guardian_links%rowtype;
  auth_record private.stripe_guardian_payment_authorizations%rowtype;
  account private.stripe_connected_accounts%rowtype;
  control private.stripe_runtime_controls%rowtype;
begin
  perform private.require_stripe_service_role();
  select * into control from private.stripe_runtime_controls where singleton for share;
  if p_environment is distinct from private.stripe_environment_for_mode(control.mode) then
    raise exception 'stripe_environment_mismatch';
  end if;
  if not control.stripe_connected_onboarding_enabled or not control.connected_accounts_approved then
    raise exception 'stripe_connected_onboarding_disabled';
  end if;
  if p_environment = 'live' and (not control.stripe_live_mode_enabled or not control.live_owner_approved) then
    raise exception 'stripe_live_disabled';
  end if;
  if p_environment = 'test' and (
    control.mode <> 'sandbox' or not control.sandbox_provider_qa_approved
    or control.stripe_live_mode_enabled or control.live_owner_approved
  ) then raise exception 'sandbox_provider_qa_not_approved'; end if;

  select * into guardian from public.profiles where id = p_guardian_user_id;
  select * into teen from public.profiles where id = p_teen_user_id;
  if guardian.id is null or guardian.role <> 'guardian' or guardian.account_status <> 'active' then
    raise exception 'active_guardian_required';
  end if;
  if guardian.date_of_birth is null or guardian.date_of_birth > (current_date - interval '18 years')::date then
    raise exception 'verified_adult_guardian_required';
  end if;
  if guardian.verification_status <> 'approved'
     or not exists (
       select 1 from public.verification_cases verification
        where verification.user_id = guardian.id
          and verification.verification_type = 'identity'
          and verification.status = 'verified'
          and (verification.expires_at is null or verification.expires_at > now())
     )
     or not exists (
       select 1 from public.verification_cases verification
        where verification.user_id = guardian.id
          and verification.verification_type = 'age'
          and verification.status = 'verified'
          and (verification.expires_at is null or verification.expires_at > now())
     ) then raise exception 'verified_guardian_identity_required'; end if;
  if teen.id is null or teen.role <> 'teen' or teen.account_status <> 'active' then
    raise exception 'eligible_teen_required';
  end if;
  if teen.date_of_birth is null
     or date_part('year', age(current_date, teen.date_of_birth)) < 13
     or date_part('year', age(current_date, teen.date_of_birth)) >= 18 then
    raise exception 'teen_age_required';
  end if;
  select * into link from public.guardian_links
   where teen_user_id = p_teen_user_id and guardian_user_id = p_guardian_user_id
     and status = 'active' and teen_consent_at is not null and guardian_consent_at is not null;
  if link.id is null then raise exception 'active_mutual_guardian_link_required'; end if;
  select * into auth_record from private.stripe_guardian_payment_authorizations
   where teen_user_id = p_teen_user_id and guardian_user_id = p_guardian_user_id
     and guardian_link_id = link.id and environment = p_environment
     and status = 'active' and teen_requested_at is not null
     and guardian_accepted_at is not null and revoked_at is null
   order by guardian_accepted_at desc limit 1;
  if auth_record.id is null then raise exception 'payment_specific_guardian_consent_required'; end if;

  if p_environment = 'test' and not exists (
    select 1 from auth.users guardian_auth
    join auth.users teen_auth on teen_auth.id = p_teen_user_id
    where guardian_auth.id = p_guardian_user_id
      and guardian_auth.email_confirmed_at is not null
      and teen_auth.email_confirmed_at is not null
      and lower(split_part(guardian_auth.email, '@', 2)) = 'qa.mortapp.org'
      and lower(split_part(teen_auth.email, '@', 2)) = 'qa.mortapp.org'
  ) then raise exception 'sandbox_test_account_required'; end if;

  -- Do not share one guardian-owned Stripe account across multiple teen
  -- providers until Stripe has explicitly approved that exact arrangement.
  if exists (
    select 1 from private.stripe_guardian_recipient_mappings mapping
     where mapping.guardian_user_id = p_guardian_user_id
       and mapping.environment = p_environment
       and mapping.teen_user_id <> p_teen_user_id
  ) then raise exception 'guardian_multi_teen_account_mapping_not_approved'; end if;

  select * into account from private.stripe_connected_accounts
   where user_id = p_guardian_user_id and environment = p_environment;
  return jsonb_build_object(
    'ok', true, 'existing', account.id is not null,
    'provider_account_id', account.provider_account_id,
    'connected_account_record_id', account.id,
    'guardian_user_id', p_guardian_user_id,
    'teen_user_id', p_teen_user_id,
    'authorization_id', auth_record.id,
    'environment', p_environment
  );
end;
$$;

create or replace function public.stripe_server_record_guardian_connected_account(
  p_guardian_user_id uuid, p_teen_user_id uuid, p_environment text,
  p_provider_account_id text, p_country text default 'US',
  p_default_currency text default 'USD'
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  prepared jsonb;
  account private.stripe_connected_accounts%rowtype;
  auth_record private.stripe_guardian_payment_authorizations%rowtype;
  mapping private.stripe_guardian_recipient_mappings%rowtype;
begin
  perform private.require_stripe_service_role();
  prepared := public.stripe_server_prepare_guardian_connected_account(
    p_guardian_user_id, p_teen_user_id, p_environment
  );
  if p_provider_account_id is null or p_provider_account_id !~ '^acct_[A-Za-z0-9]+$' then
    raise exception 'provider_account_reference_required';
  end if;
  if prepared->>'existing' = 'true'
     and prepared->>'provider_account_id' is distinct from p_provider_account_id then
    raise exception 'guardian_connected_account_reference_conflict';
  end if;

  insert into private.stripe_connected_accounts(
    user_id, environment, provider_account_id, country, default_currency
  ) values (
    p_guardian_user_id, p_environment, p_provider_account_id,
    upper(p_country), upper(p_default_currency)
  )
  on conflict (user_id, environment) do update
    set updated_at = now()
    where private.stripe_connected_accounts.provider_account_id = excluded.provider_account_id
  returning * into account;
  if account.id is null then raise exception 'guardian_connected_account_reference_conflict'; end if;

  select * into auth_record from private.stripe_guardian_payment_authorizations
   where id = (prepared->>'authorization_id')::uuid and status = 'active' for share;
  if auth_record.id is null then raise exception 'payment_specific_guardian_consent_required'; end if;

  insert into private.stripe_guardian_recipient_mappings(
    teen_user_id, guardian_user_id, connected_account_id, authorization_id, environment, status
  ) values (
    p_teen_user_id, p_guardian_user_id, account.id, auth_record.id, p_environment, 'active'
  )
  on conflict (teen_user_id, environment) do update
    set guardian_user_id = excluded.guardian_user_id,
        connected_account_id = excluded.connected_account_id,
        authorization_id = excluded.authorization_id,
        status = 'active', revoked_at = null, updated_at = now()
    where private.stripe_guardian_recipient_mappings.status = 'revoked'
       or (private.stripe_guardian_recipient_mappings.guardian_user_id = excluded.guardian_user_id
           and private.stripe_guardian_recipient_mappings.connected_account_id = excluded.connected_account_id)
  returning * into mapping;
  if mapping.id is null then raise exception 'active_recipient_mapping_conflict'; end if;

  insert into private.stripe_financial_audit_events(
    actor_id, environment, event_type, subject_type, subject_id, field_names
  ) values (
    p_guardian_user_id, p_environment, 'guardian_owned_connected_account_recorded',
    'connected_account', account.id,
    array['guardian_user_id','teen_user_id','provider_account_id','authorization_id']
  );
  return jsonb_build_object('ok', true, 'connected_account_record_id', account.id,
    'recipient_mapping_id', mapping.id, 'guardian_user_id', p_guardian_user_id,
    'teen_user_id', p_teen_user_id);
end;
$$;

create or replace function public.stripe_server_prepare_connected_account(
  p_user_id uuid, p_environment text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform private.require_stripe_service_role();
  raise exception 'guardian_owned_connect_required';
end;
$$;

revoke all on function public.stripe_server_prepare_guardian_connected_account(uuid,uuid,text)
  from public, anon, authenticated;
revoke all on function public.stripe_server_record_guardian_connected_account(uuid,uuid,text,text,text,text)
  from public, anon, authenticated;
revoke all on function public.stripe_server_prepare_connected_account(uuid,text)
  from public, anon, authenticated;
grant execute on function public.stripe_server_prepare_guardian_connected_account(uuid,uuid,text)
  to service_role;
grant execute on function public.stripe_server_record_guardian_connected_account(uuid,uuid,text,text,text,text)
  to service_role;
grant execute on function public.stripe_server_prepare_connected_account(uuid,text)
  to service_role;

-- A transfer can only resolve to a guardian-owned account through the current
-- payment-specific consent mapping and a still-active mutually-consented link.
create or replace function private.stripe_connected_account_for_teen(
  p_teen_user_id uuid, p_environment text
)
returns private.stripe_connected_accounts
language plpgsql
stable
security definer
set search_path = ''
as $$
declare account private.stripe_connected_accounts%rowtype;
begin
  perform private.require_stripe_service_role();
  select connected.* into account
    from private.stripe_guardian_recipient_mappings mapping
    join private.stripe_connected_accounts connected
      on connected.id = mapping.connected_account_id
     and connected.user_id = mapping.guardian_user_id
     and connected.environment = mapping.environment
    join private.stripe_guardian_payment_authorizations authorization
      on authorization.id = mapping.authorization_id
     and authorization.teen_user_id = mapping.teen_user_id
     and authorization.guardian_user_id = mapping.guardian_user_id
     and authorization.environment = mapping.environment
     and authorization.status = 'active'
     and authorization.guardian_accepted_at is not null
     and authorization.revoked_at is null
    join public.guardian_links link
      on link.id = authorization.guardian_link_id
     and link.teen_user_id = mapping.teen_user_id
     and link.guardian_user_id = mapping.guardian_user_id
     and link.status = 'active'
     and link.teen_consent_at is not null
     and link.guardian_consent_at is not null
    join public.profiles guardian
      on guardian.id = mapping.guardian_user_id
     and guardian.role = 'guardian'
     and guardian.account_status = 'active'
     and guardian.verification_status = 'approved'
     and guardian.date_of_birth <= (current_date - interval '18 years')::date
    join public.profiles teen
      on teen.id = mapping.teen_user_id
     and teen.role = 'teen'
     and teen.account_status = 'active'
     and teen.date_of_birth > (current_date - interval '18 years')::date
     and teen.date_of_birth <= (current_date - interval '13 years')::date
   where mapping.teen_user_id = p_teen_user_id
     and mapping.environment = p_environment
     and mapping.status = 'active'
     and mapping.revoked_at is null
     and exists (
       select 1 from public.verification_cases verification
        where verification.user_id = guardian.id
          and verification.verification_type = 'identity'
          and verification.status = 'verified'
          and (verification.expires_at is null or verification.expires_at > now())
     )
     and exists (
       select 1 from public.verification_cases verification
        where verification.user_id = guardian.id
          and verification.verification_type = 'age'
          and verification.status = 'verified'
          and (verification.expires_at is null or verification.expires_at > now())
     )
   limit 1;
  return account;
end;
$$;
revoke all on function private.stripe_connected_account_for_teen(uuid,text) from public, anon, authenticated;
grant execute on function private.stripe_connected_account_for_teen(uuid,text) to service_role;

-- Settlement and tip transfer preparation now resolve the teen's approved
-- recipient mapping instead of looking for a teen-owned Stripe account.
create or replace function public.stripe_server_prepare_settlement_transfer_v1(
  p_payment_intent_id uuid, p_environment text, p_eligibility_path text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  payment private.stripe_job_payment_intents%rowtype;
  settlement private.stripe_job_settlements%rowtype;
  account private.stripe_connected_accounts%rowtype;
  transfer private.stripe_job_transfers%rowtype;
begin
  perform private.require_stripe_service_role();
  select * into payment from private.stripe_job_payment_intents
   where id = p_payment_intent_id and environment = p_environment for share;
  if payment.id is null then raise exception 'payment_intent_not_found'; end if;
  if payment.normalized_state <> 'SUCCEEDED' then raise exception 'provider_confirmed_funding_required'; end if;
  select * into settlement from private.stripe_job_settlements where payment_intent_id = payment.id;
  if settlement.id is null then raise exception 'finalized_settlement_required'; end if;
  if settlement.compensated_base_cents <= 0 then raise exception 'positive_compensation_required'; end if;

  account := private.stripe_connected_account_for_teen(payment.teen_id, p_environment);
  if account.id is null or account.onboarding_status <> 'complete'
     or not account.details_submitted or not account.payouts_enabled
     or account.transfers_capability_status <> 'active'
     or account.requirements_status <> 'satisfied'
  then raise exception 'connected_account_not_ready'; end if;

  select * into transfer from private.stripe_job_transfers
   where payment_intent_id = payment.id for update;
  if transfer.id is not null then
    return jsonb_build_object('ok', true, 'existing', true,
      'transfer_record_id', transfer.id, 'provider_transfer_id', transfer.provider_transfer_id,
      'status', transfer.status, 'amount_cents', transfer.amount_cents,
      'currency_code', transfer.currency_code,
      'provider_connected_account_id', account.provider_account_id,
      'provider_source_charge_id', transfer.provider_source_charge_id,
      'transfer_group', payment.transfer_group, 'idempotency_key', transfer.idempotency_key);
  end if;

  insert into private.stripe_job_transfers(
    payment_intent_id, connected_account_id, environment, amount_cents,
    currency_code, provider_source_charge_id, idempotency_key, eligibility_path, status
  ) values (
    payment.id, account.id, p_environment, settlement.compensated_base_cents,
    payment.currency_code, payment.provider_charge_id,
    p_environment || ':settlement-transfer:' || settlement.id::text,
    p_eligibility_path, 'pending'
  ) returning * into transfer;

  return jsonb_build_object('ok', true, 'existing', false,
    'transfer_record_id', transfer.id, 'amount_cents', transfer.amount_cents,
    'currency_code', transfer.currency_code,
    'provider_connected_account_id', account.provider_account_id,
    'provider_source_charge_id', transfer.provider_source_charge_id,
    'transfer_group', payment.transfer_group, 'idempotency_key', transfer.idempotency_key);
end;
$$;

create or replace function public.stripe_server_prepare_tip_transfer_v1(
  p_tip_attempt_id uuid, p_environment text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  tip private.stripe_tip_attempts%rowtype;
  account private.stripe_connected_accounts%rowtype;
  transfer private.stripe_tip_transfers%rowtype;
begin
  perform private.require_stripe_service_role();
  select * into tip from private.stripe_tip_attempts
   where id = p_tip_attempt_id and environment = p_environment for share;
  if tip.id is null then raise exception 'tip_attempt_not_found'; end if;
  if tip.normalized_state <> 'SUCCEEDED' then raise exception 'tip_provider_confirmation_required'; end if;
  account := private.stripe_connected_account_for_teen(tip.worker_id, p_environment);
  if account.id is null or account.onboarding_status <> 'complete'
     or not account.payouts_enabled or account.transfers_capability_status <> 'active'
     or account.requirements_status <> 'satisfied'
  then raise exception 'connected_account_not_ready'; end if;
  select * into transfer from private.stripe_tip_transfers
   where tip_attempt_id = tip.id for update;
  if transfer.id is not null then
    return jsonb_build_object('ok', true, 'existing', true,
      'tip_transfer_id', transfer.id, 'provider_transfer_id', transfer.provider_transfer_id,
      'status', transfer.status);
  end if;
  insert into private.stripe_tip_transfers(
    tip_attempt_id, connected_account_id, environment, amount_cents,
    currency_code, idempotency_key
  ) values (
    tip.id, account.id, p_environment, tip.teen_amount_cents, tip.currency_code,
    p_environment || ':tip-transfer:' || tip.id::text
  ) returning * into transfer;
  return jsonb_build_object('ok', true, 'existing', false,
    'tip_transfer_id', transfer.id, 'amount_cents', transfer.amount_cents,
    'currency_code', transfer.currency_code,
    'provider_connected_account_id', account.provider_account_id,
    'provider_source_charge_id', null, 'idempotency_key', transfer.idempotency_key);
end;
$$;

revoke all on function public.stripe_server_prepare_settlement_transfer_v1(uuid,text,text)
  from public, anon, authenticated;
revoke all on function public.stripe_server_prepare_tip_transfer_v1(uuid,text)
  from public, anon, authenticated;
grant execute on function public.stripe_server_prepare_settlement_transfer_v1(uuid,text,text)
  to service_role;
grant execute on function public.stripe_server_prepare_tip_transfer_v1(uuid,text)
  to service_role;

create or replace function public.stripe_server_prepare_transfer(
  p_contract_id uuid, p_environment text, p_eligibility_path text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  control private.stripe_runtime_controls%rowtype;
  contract public.job_contracts%rowtype;
  payment private.stripe_job_payment_intents%rowtype;
  account private.stripe_connected_accounts%rowtype;
  existing private.stripe_job_transfers%rowtype;
  active_dispute boolean;
  active_nonpayment_dispute boolean;
  idem text;
begin
  perform private.require_stripe_service_role();
  select * into control from private.stripe_runtime_controls where singleton for share;
  if p_environment <> private.stripe_environment_for_mode(control.mode) then raise exception 'stripe_environment_mismatch'; end if;
  if not control.stripe_transfers_enabled or not control.payouts_approved then raise exception 'stripe_transfers_disabled'; end if;
  if p_environment = 'live' and (not control.stripe_live_mode_enabled or not control.live_owner_approved) then raise exception 'stripe_live_disabled'; end if;
  if p_eligibility_path not in ('mutual_completion_confirmed', 'completion_confirmed_after_review', 'completion_without_code_approved', 'partial_completion_approved', 'authorized_safety_exit_payment') then raise exception 'invalid_transfer_eligibility_path'; end if;
  select * into contract from public.job_contracts where id = p_contract_id for share;
  if contract.id is null or contract.status <> 'completed' then raise exception 'completed_contract_required'; end if;
  select * into payment from private.stripe_job_payment_intents
    where contract_id = contract.id and environment = p_environment order by created_at desc limit 1 for update;
  if payment.id is null or payment.status <> 'funded' or payment.provider_charge_id is null then raise exception 'funded_payment_required'; end if;

  account := private.stripe_connected_account_for_teen(contract.teen_id, p_environment);
  if account.id is null or not account.payouts_enabled
     or account.transfers_capability_status <> 'active'
     or account.onboarding_status <> 'complete'
     or account.requirements_status <> 'satisfied'
  then raise exception 'eligible_guardian_connected_account_required'; end if;

  select exists(select 1 from private.stripe_job_disputes dispute
    where dispute.payment_intent_id = payment.id and dispute.status not in ('won', 'closed'))
    into active_dispute;
  select exists(select 1 from public.payment_disputes dispute
    where dispute.contract_id = contract.id and dispute.status not in ('resolved', 'closed', 'dismissed'))
    into active_nonpayment_dispute;
  if active_dispute or active_nonpayment_dispute then raise exception 'active_dispute_blocks_transfer'; end if;
  if exists(select 1 from private.stripe_job_refunds refund
    where refund.payment_intent_id = payment.id and refund.status = 'succeeded')
  then raise exception 'refund_blocks_transfer'; end if;

  select * into existing from private.stripe_job_transfers where payment_intent_id = payment.id;
  idem := p_environment || ':job:' || contract.id::text || ':transfer:1';
  return jsonb_build_object(
    'ok', true, 'existing', existing.id is not null, 'transfer_record_id', existing.id,
    'provider_transfer_id', existing.provider_transfer_id,
    'payment_record_id', payment.id, 'provider_source_charge_id', payment.provider_charge_id,
    'provider_connected_account_id', account.provider_account_id,
    'guardian_user_id', account.user_id, 'teen_user_id', contract.teen_id,
    'amount_cents', payment.earnings_amount_cents, 'currency_code', payment.currency_code,
    'transfer_group', payment.transfer_group, 'idempotency_key', idem,
    'eligibility_path', p_eligibility_path
  );
end;
$$;

revoke all on function public.stripe_server_prepare_transfer(uuid,text,text)
  from public, anon, authenticated;
grant execute on function public.stripe_server_prepare_transfer(uuid,text,text)
  to service_role;

-- Teen-facing status is deliberately read-only and omits guardian KYC/bank data.
create or replace function public.get_my_stripe_recipient_status()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  teen_id uuid := auth.uid();
  v_environment text;
  authorization private.stripe_guardian_payment_authorizations%rowtype;
  mapping private.stripe_guardian_recipient_mappings%rowtype;
  account private.stripe_connected_accounts%rowtype;
begin
  if teen_id is null then raise exception 'authentication_required' using errcode = '42501'; end if;
  if not exists (select 1 from public.profiles where id = teen_id and role = 'teen') then
    raise exception 'teen_account_required' using errcode = '42501';
  end if;
  select private.stripe_environment_for_mode(mode) into v_environment
    from private.stripe_runtime_controls where singleton;
  select * into authorization from private.stripe_guardian_payment_authorizations
   where teen_user_id = teen_id and private.stripe_guardian_payment_authorizations.environment = v_environment
   order by created_at desc limit 1;
  select * into mapping from private.stripe_guardian_recipient_mappings
   where teen_user_id = teen_id and private.stripe_guardian_recipient_mappings.environment = v_environment and status = 'active'
     and revoked_at is null;
  if mapping.id is not null then
    select * into account from private.stripe_connected_accounts
     where id = mapping.connected_account_id and user_id = mapping.guardian_user_id
       and environment = mapping.environment;
  end if;
  return jsonb_build_object(
    'status', case
      when mapping.id is not null and account.id is not null and not exists (
        select 1 from public.profiles guardian
         where guardian.id = mapping.guardian_user_id
           and guardian.role = 'guardian' and guardian.account_status = 'active'
           and guardian.verification_status = 'approved'
           and guardian.date_of_birth <= (current_date - interval '18 years')::date
           and exists (
             select 1 from public.verification_cases verification
              where verification.user_id = guardian.id
                and verification.verification_type = 'identity'
                and verification.status = 'verified'
                and (verification.expires_at is null or verification.expires_at > now())
           )
           and exists (
             select 1 from public.verification_cases verification
              where verification.user_id = guardian.id
                and verification.verification_type = 'age'
                and verification.status = 'verified'
                and (verification.expires_at is null or verification.expires_at > now())
           )
      ) then 'review_required'
      when mapping.id is not null and account.id is not null then account.onboarding_status
      when authorization.status = 'teen_requested' then 'guardian_consent_pending'
      when authorization.status = 'revoked' then 'revoked'
      when authorization.status = 'review_required' then 'review_required'
      else 'not_started' end,
    'payment_authorization_status', authorization.status,
    'guardian_consent_pending', authorization.status = 'teen_requested',
    'recipient_ready', coalesce(
      account.onboarding_status = 'complete'
      and account.details_submitted
      and account.payouts_enabled
      and account.transfers_capability_status = 'active'
      and account.requirements_status = 'satisfied'
      and exists (
        select 1 from public.profiles guardian
         where guardian.id = mapping.guardian_user_id
           and guardian.role = 'guardian' and guardian.account_status = 'active'
           and guardian.verification_status = 'approved'
           and guardian.date_of_birth <= (current_date - interval '18 years')::date
           and exists (
             select 1 from public.verification_cases verification
              where verification.user_id = guardian.id
                and verification.verification_type = 'identity'
                and verification.status = 'verified'
                and (verification.expires_at is null or verification.expires_at > now())
           )
           and exists (
             select 1 from public.verification_cases verification
              where verification.user_id = guardian.id
                and verification.verification_type = 'age'
                and verification.status = 'verified'
                and (verification.expires_at is null or verification.expires_at > now())
           )
      )
      and exists (
        select 1 from public.profiles teen
         where teen.id = mapping.teen_user_id
           and teen.role = 'teen' and teen.account_status = 'active'
           and teen.date_of_birth > (current_date - interval '18 years')::date
           and teen.date_of_birth <= (current_date - interval '13 years')::date
      ), false
    ),
    'provider', 'stripe'
  );
end;
$$;

create or replace function public.get_my_pending_stripe_guardian_payment_setups()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare guardian_id uuid := auth.uid(); result jsonb;
begin
  if guardian_id is null then raise exception 'authentication_required' using errcode = '42501'; end if;
  if not exists (
    select 1 from public.profiles
     where id = guardian_id and role = 'guardian' and account_status = 'active'
       and verification_status = 'approved'
       and date_of_birth is not null
       and date_of_birth <= (current_date - interval '18 years')::date
  ) or not exists (
    select 1 from public.verification_cases verification
     where verification.user_id = guardian_id
       and verification.verification_type = 'identity'
       and verification.status = 'verified'
       and (verification.expires_at is null or verification.expires_at > now())
  ) or not exists (
    select 1 from public.verification_cases verification
     where verification.user_id = guardian_id
       and verification.verification_type = 'age'
       and verification.status = 'verified'
       and (verification.expires_at is null or verification.expires_at > now())
  ) then raise exception 'verified_adult_guardian_required' using errcode = '42501'; end if;

  select coalesce(jsonb_agg(jsonb_build_object(
    'authorization_id', authorization.id,
    'teen_user_id', teen.id,
    'teen_display_name', coalesce(nullif(btrim(teen.display_name), ''), 'MORT teen'),
    'consent_version', authorization.consent_version,
    'needs_consent', authorization.status = 'teen_requested',
    'requested_at', authorization.teen_requested_at
  ) order by authorization.teen_requested_at), '[]'::jsonb)
  into result
  from private.stripe_guardian_payment_authorizations authorization
  join public.profiles teen on teen.id = authorization.teen_user_id
  join public.guardian_links link
    on link.id = authorization.guardian_link_id
   and link.teen_user_id = authorization.teen_user_id
   and link.guardian_user_id = guardian_id
   and link.status = 'active'
   and link.teen_consent_at is not null
   and link.guardian_consent_at is not null
  where authorization.guardian_user_id = guardian_id
    and authorization.status in ('teen_requested','active')
    and authorization.revoked_at is null
    and (
      authorization.status = 'teen_requested'
      or not exists (
        select 1
          from private.stripe_guardian_recipient_mappings mapping
          join private.stripe_connected_accounts connected
            on connected.id = mapping.connected_account_id
           and connected.user_id = guardian_id
           and connected.environment = mapping.environment
         where mapping.authorization_id = authorization.id
           and mapping.status = 'active'
           and mapping.revoked_at is null
           and connected.onboarding_status = 'complete'
           and connected.details_submitted
           and connected.payouts_enabled
           and connected.transfers_capability_status = 'active'
           and connected.requirements_status = 'satisfied'
      )
    )
    and authorization.environment = (
      select private.stripe_environment_for_mode(mode)
      from private.stripe_runtime_controls where singleton
    );
  return jsonb_build_object('ok', true, 'pending', result);
end;
$$;

revoke all on function public.get_my_stripe_recipient_status() from public, anon;
revoke all on function public.get_my_pending_stripe_guardian_payment_setups() from public, anon;
grant execute on function public.get_my_stripe_recipient_status() to authenticated;
grant execute on function public.get_my_pending_stripe_guardian_payment_setups() to authenticated;

create or replace function public.get_my_stripe_guardian_payment_setup_options()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare result jsonb;
begin
  if auth.uid() is null then raise exception 'authentication_required' using errcode = '42501'; end if;
  if not exists (select 1 from public.profiles where id = auth.uid() and role = 'teen' and account_status = 'active') then
    raise exception 'teen_account_required' using errcode = '42501';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object(
    'guardian_link_id', link.id,
    'guardian_user_id', link.guardian_user_id,
    'guardian_display_name', coalesce(nullif(btrim(guardian.display_name), ''), 'Guardian')
  ) order by link.created_at), '[]'::jsonb)
  into result
  from public.guardian_links link
  join public.profiles guardian on guardian.id = link.guardian_user_id
  where link.teen_user_id = auth.uid()
    and link.status = 'active'
    and link.teen_consent_at is not null
    and link.guardian_consent_at is not null
    and guardian.role = 'guardian'
    and guardian.account_status = 'active';
  return jsonb_build_object('ok', true, 'guardians', result);
end;
$$;
revoke all on function public.get_my_stripe_guardian_payment_setup_options() from public, anon;
grant execute on function public.get_my_stripe_guardian_payment_setup_options() to authenticated;


-- Funding quotes must evaluate the currently authorized guardian-owned account.
create or replace function public.stripe_server_create_job_funding_quote_v1(
  p_payer_id uuid,
  p_contract_id uuid,
  p_request_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_now timestamptz := clock_timestamp();
  v_control private.stripe_runtime_controls%rowtype;
  v_environment text;
  v_contract public.job_contracts%rowtype;
  v_job public.jobs%rowtype;
  v_obligation public.job_payment_obligations%rowtype;
  v_payer public.profiles%rowtype;
  v_worker public.profiles%rowtype;
  v_fee_policy private.stripe_financial_policy_versions%rowtype;
  v_fair record;
  v_account private.stripe_connected_accounts%rowtype;
  v_readiness text;
  v_fee integer;
  v_request_hash text;
  v_existing private.stripe_job_funding_quotes%rowtype;
  v_quote private.stripe_job_funding_quotes%rowtype;
  v_quote_id uuid := gen_random_uuid();
  v_superseded_id uuid;
begin
  perform private.require_stripe_service_role();
  if p_payer_id is null or p_contract_id is null or p_request_id is null then
    raise exception 'funding_quote_identifiers_required';
  end if;
  select * into v_control from private.stripe_runtime_controls where singleton for share;
  v_environment := private.stripe_environment_for_mode(v_control.mode);
  if v_environment is null then raise exception 'stripe_mode_disabled'; end if;
  if not v_control.stripe_payments_enabled or not v_control.stripe_job_funding_enabled then
    raise exception 'stripe_job_funding_disabled';
  end if;
  if v_environment = 'live' and (
    not v_control.stripe_live_mode_enabled or not v_control.live_owner_approved
  ) then
    raise exception 'stripe_live_disabled';
  end if;

  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
    v_environment || ':' || p_payer_id::text || ':' || p_contract_id::text, 0
  ));
  v_request_hash := encode(extensions.digest(
    convert_to(jsonb_build_object('contract_id', p_contract_id)::text, 'utf8'), 'sha256'
  ), 'hex');
  select * into v_existing
  from private.stripe_job_funding_quotes
  where environment = v_environment and payer_id = p_payer_id and request_id = p_request_id;
  if v_existing.id is not null then
    if v_existing.request_payload_sha256 <> v_request_hash then
      raise exception 'funding_quote_request_conflict';
    end if;
    return private.job_funding_quote_dto_v1(v_existing) || jsonb_build_object('idempotent', true);
  end if;

  select * into v_contract from public.job_contracts where id = p_contract_id for share;
  if v_contract.id is null or v_contract.adult_id is null or v_contract.adult_id <> p_payer_id then
    raise exception 'adult_contract_party_required' using errcode = '42501';
  end if;
  if v_contract.status <> 'active' or v_contract.active_version_id is null then
    raise exception 'active_contract_required';
  end if;
  select * into v_job from public.jobs where id = v_contract.job_id for share;
  if v_job.id is null or v_job.poster_id <> p_payer_id then
    raise exception 'fundable_job_required';
  end if;
  select * into v_payer from public.profiles where id = v_contract.adult_id;
  select * into v_worker from public.profiles where id = v_contract.teen_id;
  if v_payer.id is null or v_worker.id is null
     or v_payer.role <> 'adult' or v_worker.role <> 'teen'
     or v_payer.account_status <> 'active' or v_worker.account_status <> 'active' then
    raise exception 'eligible_contract_parties_required';
  end if;
  if v_environment = 'test' and (not v_payer.is_test_account or not v_worker.is_test_account) then
    raise exception 'sandbox_test_contract_required';
  end if;
  select * into v_obligation
  from public.job_payment_obligations
  where contract_id = v_contract.id
    and contract_version_id = v_contract.active_version_id
  for share;
  if v_obligation.id is null or v_obligation.amount_cents <= 0
     or v_obligation.obligated_poster_id <> p_payer_id
     or v_obligation.worker_id <> v_contract.teen_id then
    raise exception 'fundable_obligation_required';
  end if;
  if v_obligation.currency_code <> v_control.currency_code then
    raise exception 'funding_quote_currency_mismatch';
  end if;

  select * into v_fee_policy
  from private.resolve_financial_policy_v1(
    v_environment, 'service_fee', v_obligation.currency_code, 'global', v_now
  );
  if v_fee_policy.id is null then raise exception 'service_fee_policy_missing'; end if;
  select * into v_fair
  from private.evaluate_fair_pay_v1(
    v_obligation.amount_cents, v_environment, v_obligation.currency_code,
    v_job.category, v_now
  );
  if not v_fair.may_continue then raise exception 'fair_pay_rejected'; end if;

  v_fee := private.calculate_mort_service_fee_v1(v_obligation.amount_cents, v_fee_policy.id);
  if v_obligation.amount_cents + v_fee > 100000000 then
    raise exception 'payment_amount_limit_exceeded';
  end if;

  v_account := private.stripe_connected_account_for_teen(v_contract.teen_id, v_environment);
  v_readiness := case
    when v_account.id is null then 'NOT_STARTED'
    when v_account.onboarding_status in ('restricted', 'disconnected')
      or v_account.requirements_status = 'restricted' then 'RESTRICTED'
    when v_account.onboarding_status = 'action_required'
      or v_account.requirements_status in ('currently_due', 'past_due') then 'ACTION_REQUIRED'
    when v_account.onboarding_status = 'complete'
      and v_account.details_submitted and v_account.payouts_enabled
      and v_account.transfers_capability_status = 'active'
      and v_account.requirements_status = 'satisfied'
      and v_account.guardian_requirement_status = 'provider_managed_satisfied'
      then 'READY_FOR_TRANSFER'
    else 'PENDING'
  end;

  update private.stripe_job_funding_quotes
  set state = 'EXPIRED', expired_at = v_now
  where environment = v_environment
    and payer_id = p_payer_id
    and contract_version_id = v_contract.active_version_id
    and state = 'ACTIVE'
    and expires_at <= v_now;

  update private.stripe_job_funding_quotes
  set state = 'SUPERSEDED', superseded_at = v_now
  where environment = v_environment
    and payer_id = p_payer_id
    and contract_version_id = v_contract.active_version_id
    and state = 'ACTIVE'
  returning id into v_superseded_id;

  insert into private.stripe_job_funding_quotes (
    id, environment, payer_id, worker_id, job_id, contract_id,
    contract_version_id, obligation_id, base_pay_cents, service_fee_cents,
    authoritative_total_cents, currency_code, financial_policy_version_id,
    fair_pay_policy_version_id, fair_pay_decision, connected_account_id,
    connected_account_readiness, payment_eligibility, provider_availability,
    request_id, request_payload_sha256, state, created_at, expires_at
  ) values (
    v_quote_id, v_environment, p_payer_id, v_contract.teen_id, v_contract.job_id,
    v_contract.id, v_contract.active_version_id, v_obligation.id,
    v_obligation.amount_cents, v_fee, v_obligation.amount_cents + v_fee,
    v_obligation.currency_code, v_fee_policy.id, v_fair.policy_version_id,
    v_fair.decision, v_account.id, v_readiness,
    v_readiness = 'READY_FOR_TRANSFER', 'NOT_CHECKED', p_request_id,
    v_request_hash, 'ACTIVE', v_now,
    v_now + pg_catalog.make_interval(secs => v_fee_policy.quote_ttl_seconds)
  ) returning * into v_quote;

  if v_superseded_id is not null then
    update private.stripe_job_funding_quotes
    set superseded_by_quote_id = v_quote.id
    where id = v_superseded_id;
  end if;
  return private.job_funding_quote_dto_v1(v_quote) || jsonb_build_object('idempotent', false);
end;
$$;

-- Financial operations require an active teen-to-guardian mapping before an
-- execution claim is issued.
create or replace function public.stripe_server_load_resolution_for_execution(
  p_actor_id uuid,
  p_resolution_id uuid,
  p_environment text,
  p_request_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_control private.stripe_runtime_controls%rowtype;
  v_resolution private.stripe_payment_resolutions%rowtype;
  v_payment private.stripe_job_payment_intents%rowtype;
  v_account private.stripe_connected_accounts%rowtype;
begin
  perform private.require_stripe_service_role();
  if not private.has_stripe_financial_role(p_actor_id, array['payment_operations']) then raise exception 'payment_operations_role_required'; end if;
  select * into v_control from private.stripe_runtime_controls where singleton for share;
  if p_environment <> private.stripe_environment_for_mode(v_control.mode) or p_environment <> 'test' then raise exception 'stripe_live_disabled'; end if;
  if not v_control.stripe_transfers_enabled or not v_control.payouts_approved then raise exception 'stripe_transfers_disabled'; end if;
  select * into v_resolution from private.stripe_payment_resolutions where id = p_resolution_id and environment = p_environment for update;
  if v_resolution.id is null then raise exception 'payment_resolution_not_found'; end if;
  if v_resolution.reviewer_id = p_actor_id then raise exception 'reviewer_financial_operator_separation_required'; end if;
  if v_resolution.status = 'completed' then
    return jsonb_build_object('ok', true, 'replayed', true, 'resolution_id', v_resolution.id, 'status', v_resolution.status);
  end if;
  if v_resolution.status not in ('reviewed_pending_financial_execution', 'financial_execution_started', 'provider_processing') then raise exception 'payment_resolution_not_executable'; end if;
  if v_resolution.execution_request_id is not null and v_resolution.execution_request_id <> p_request_id then raise exception 'resolution_execution_already_claimed'; end if;
  if v_resolution.refund_amount_cents > 0 and not v_control.stripe_refunds_enabled then raise exception 'stripe_refunds_disabled'; end if;
  if v_resolution.dispute_id is not null and exists (
    select 1 from public.payment_disputes dispute where dispute.id = v_resolution.dispute_id and dispute.status not in ('resolved_payment_recommended', 'resolved_partial_payment_recommended')
  ) then raise exception 'resolution_changed_or_reopened'; end if;
  select * into v_payment from private.stripe_job_payment_intents where id = v_resolution.payment_intent_id for update;
  if v_payment.status not in ('funded', 'disputed', 'transfer_pending') then raise exception 'payment_state_blocks_resolution'; end if;
  v_account := private.stripe_connected_account_for_teen(v_payment.teen_id, p_environment);
  if v_account.id is not null and (
    v_account.onboarding_status <> 'complete' or not v_account.payouts_enabled
    or v_account.transfers_capability_status <> 'active'
    or v_account.requirements_status <> 'satisfied'
  ) then v_account := null; end if;
  if v_account.id is null then raise exception 'eligible_connected_account_required'; end if;
  update private.stripe_payment_resolutions set
    status = 'financial_execution_started', financial_operator_id = p_actor_id,
    execution_request_id = p_request_id, updated_at = now()
  where id = v_resolution.id returning * into v_resolution;
  insert into private.stripe_financial_audit_events(actor_id, environment, event_type, subject_type, subject_id, safe_reason_code, field_names)
  values (p_actor_id, p_environment, 'resolution_execution_claimed', 'stripe_payment_resolution', v_resolution.id, 'server_resolution_loaded', array['financial_operator_id', 'execution_request_id']);
  return jsonb_build_object(
    'ok', true, 'replayed', false, 'resolution_id', v_resolution.id,
    'transfer_amount_cents', v_resolution.transfer_amount_cents,
    'refund_amount_cents', v_resolution.refund_amount_cents,
    'currency_code', v_resolution.currency_code,
    'provider_connected_account_id', v_account.provider_account_id,
    'provider_source_charge_id', v_payment.provider_charge_id,
    'provider_payment_intent_id', v_payment.provider_payment_intent_id,
    'transfer_idempotency_key', v_resolution.transfer_idempotency_key,
    'refund_idempotency_key', v_resolution.refund_idempotency_key
  );
end;
$$;

-- Provider results must remain reconcilable against the historical destination
-- even if a guardian revokes authorization after a transfer has already started.
create or replace function public.stripe_server_record_resolution_result(
  p_resolution_id uuid,
  p_environment text,
  p_provider_transfer_id text,
  p_provider_refund_id text,
  p_provider_status text,
  p_safe_failure_code text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_resolution private.stripe_payment_resolutions%rowtype;
  v_payment private.stripe_job_payment_intents%rowtype;
  v_account private.stripe_connected_accounts%rowtype;
  v_status text;
begin
  perform private.require_stripe_service_role();
  select * into v_resolution from private.stripe_payment_resolutions where id = p_resolution_id and environment = p_environment for update;
  if v_resolution.id is null then raise exception 'payment_resolution_not_found'; end if;
  if v_resolution.status = 'completed' then return jsonb_build_object('ok', true, 'replayed', true, 'status', v_resolution.status); end if;
  if v_resolution.status not in ('financial_execution_started', 'provider_processing') then raise exception 'resolution_execution_not_claimed'; end if;
  select * into v_payment from private.stripe_job_payment_intents where id = v_resolution.payment_intent_id for update;
  -- Keep historical mapping lookup so a transfer already executed at Stripe
  -- can still be reconciled if guardian authorization was revoked mid-flight.
  select connected.* into v_account
    from private.stripe_guardian_recipient_mappings mapping
    join private.stripe_connected_accounts connected
      on connected.id = mapping.connected_account_id
     and connected.user_id = mapping.guardian_user_id
     and connected.environment = mapping.environment
   where mapping.teen_user_id = v_payment.teen_id
     and mapping.environment = p_environment
   order by mapping.created_at desc
   limit 1;
  if v_resolution.transfer_amount_cents > 0 and p_provider_transfer_id !~ '^tr_[A-Za-z0-9]+$' then raise exception 'provider_transfer_reference_required'; end if;
  if v_resolution.refund_amount_cents > 0 and p_provider_refund_id !~ '^re_[A-Za-z0-9]+$' then raise exception 'provider_refund_reference_required'; end if;
  v_status := case p_provider_status when 'succeeded' then 'completed' when 'processing' then 'provider_processing' else 'failed' end;
  if p_provider_status = 'succeeded' and v_resolution.transfer_amount_cents > 0 then
    if v_account.id is null then raise exception 'guardian_destination_reconciliation_required'; end if;
    insert into private.stripe_job_transfers(
      payment_intent_id, connected_account_id, environment, amount_cents, currency_code,
      provider_transfer_id, provider_source_charge_id, idempotency_key, eligibility_path, status, transferred_at
    ) values (
      v_payment.id, v_account.id, p_environment, v_resolution.transfer_amount_cents, v_resolution.currency_code,
      p_provider_transfer_id, v_payment.provider_charge_id, v_resolution.transfer_idempotency_key,
      v_resolution.eligibility_path, 'paid', now()
    ) on conflict (payment_intent_id) do update set
      provider_transfer_id = coalesce(private.stripe_job_transfers.provider_transfer_id, excluded.provider_transfer_id),
      status = 'paid', transferred_at = coalesce(private.stripe_job_transfers.transferred_at, now()), updated_at = now();
  end if;
  if p_provider_status = 'succeeded' and v_resolution.refund_amount_cents > 0 then
    insert into private.stripe_job_refunds(payment_intent_id, requested_by, environment, amount_cents, provider_refund_id, idempotency_key, reason_code, status)
    values (v_payment.id, v_resolution.financial_operator_id, p_environment, v_resolution.refund_amount_cents, p_provider_refund_id, v_resolution.refund_idempotency_key, 'reviewed_partial_resolution', 'succeeded')
    on conflict (environment, idempotency_key) do update set provider_refund_id = excluded.provider_refund_id, status = 'succeeded', updated_at = now();
  end if;
  update private.stripe_payment_resolutions set
    status = v_status, provider_transfer_id = p_provider_transfer_id,
    provider_refund_id = p_provider_refund_id, safe_failure_code = left(p_safe_failure_code, 120),
    executed_at = case when v_status = 'completed' then now() else executed_at end, updated_at = now()
  where id = v_resolution.id returning * into v_resolution;
  if v_status = 'completed' then
    update private.stripe_job_payment_intents set status = case when v_resolution.refund_amount_cents > 0 then 'partially_refunded' else 'transferred' end, updated_at = now() where id = v_payment.id;
    update public.job_contracts set status = 'completed', closed_at = now() where id = v_resolution.contract_id;
    update public.applications set status = 'completed', updated_at = now() where id = (select application_id from public.job_contracts where id = v_resolution.contract_id);
    update public.jobs set status = 'closed', updated_at = now() where id = (select job_id from public.job_contracts where id = v_resolution.contract_id);
    update public.job_arrival_handshakes set execution_state = 'completed', updated_at = now() where application_id = (select application_id from public.job_contracts where id = v_resolution.contract_id);
    update public.job_payment_obligations set status = 'due', became_due_at = coalesce(became_due_at, now()) where id = v_payment.obligation_id and status in ('pending_release', 'disputed');
    if v_resolution.dispute_id is not null then
      insert into public.payment_dispute_timeline(dispute_id, actor_id, event_type, event_summary)
      values (v_resolution.dispute_id, v_resolution.financial_operator_id, 'provider_resolution_completed', 'The approved server resolution completed through the payment provider.');
    end if;
  end if;
  insert into private.stripe_financial_audit_events(actor_id, environment, event_type, subject_type, subject_id, safe_reason_code, field_names)
  values (v_resolution.financial_operator_id, p_environment, 'resolution_provider_result', 'stripe_payment_resolution', v_resolution.id, v_status, array['status', 'provider_transfer_id', 'provider_refund_id']);
  return jsonb_build_object('ok', true, 'replayed', false, 'resolution_id', v_resolution.id, 'status', v_resolution.status);
end;
$$;

revoke all on function public.stripe_server_create_job_funding_quote_v1(uuid,uuid,uuid)
  from public, anon, authenticated;
grant execute on function public.stripe_server_create_job_funding_quote_v1(uuid,uuid,uuid)
  to service_role;
revoke all on function public.stripe_server_load_resolution_for_execution(uuid,uuid,text,uuid)
  from public, anon, authenticated;
grant execute on function public.stripe_server_load_resolution_for_execution(uuid,uuid,text,uuid)
  to service_role;
revoke all on function public.stripe_server_record_resolution_result(uuid,text,text,text,text,text)
  from public, anon, authenticated;
grant execute on function public.stripe_server_record_resolution_result(uuid,text,text,text,text,text)
  to service_role;
),
  status text not null default 'teen_requested'
    check (status in ('teen_requested','active','revoked','review_required')),
  teen_requested_at timestamptz not null default now(),
  guardian_accepted_at timestamptz,
  guardian_accepted_by uuid references auth.users(id) on delete restrict,
  revoked_at timestamptz,
  revoked_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check ((status = 'active') = (guardian_accepted_at is not null and revoked_at is null)),
  unique (teen_user_id, guardian_user_id, environment, consent_version)
);

create unique index stripe_guardian_payment_auth_active_teen_env
  on private.stripe_guardian_payment_authorizations(teen_user_id, environment)
  where status = 'active';

create table private.stripe_guardian_recipient_mappings (
  id uuid primary key default gen_random_uuid(),
  teen_user_id uuid not null references auth.users(id) on delete restrict,
  guardian_user_id uuid not null references auth.users(id) on delete restrict,
  connected_account_id uuid not null references private.stripe_connected_accounts(id) on delete restrict,
  authorization_id uuid not null references private.stripe_guardian_payment_authorizations(id) on delete restrict,
  environment text not null check (environment in ('test','live')),
  status text not null default 'active' check (status in ('active','revoked','review_required')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  revoked_at timestamptz,
  unique (teen_user_id, environment),
  check ((status = 'revoked') = (revoked_at is not null))
);

create index stripe_guardian_recipient_account_idx
  on private.stripe_guardian_recipient_mappings(connected_account_id, environment, status);
create index stripe_guardian_recipient_owner_idx
  on private.stripe_guardian_recipient_mappings(guardian_user_id, environment, status);

alter table private.stripe_guardian_payment_authorizations enable row level security;
alter table private.stripe_guardian_payment_authorizations force row level security;
alter table private.stripe_guardian_recipient_mappings enable row level security;
alter table private.stripe_guardian_recipient_mappings force row level security;

revoke all on private.stripe_guardian_payment_authorizations from public, anon, authenticated;
revoke all on private.stripe_guardian_recipient_mappings from public, anon, authenticated;
grant select, insert, update, delete on private.stripe_guardian_payment_authorizations to service_role;
grant select, insert, update, delete on private.stripe_guardian_recipient_mappings to service_role;

-- A teen must initiate payment-specific setup. An active Guardian Mode link alone
-- is not sufficient authorization to create a Stripe account or receive transfers.
create or replace function public.stripe_server_record_transfer(
  p_contract_id uuid, p_environment text, p_eligibility_path text,
  p_provider_transfer_id text, p_provider_status text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  control private.stripe_runtime_controls%rowtype;
  contract public.job_contracts%rowtype;
  payment private.stripe_job_payment_intents%rowtype;
  account private.stripe_connected_accounts%rowtype;
  transfer private.stripe_job_transfers%rowtype;
  mapped_status text;
  idempotency text;
begin
  perform private.require_stripe_service_role();
  if p_provider_transfer_id is null or p_provider_transfer_id !~ '^tr_[A-Za-z0-9]+$' then
    raise exception 'provider_transfer_reference_required';
  end if;
  select * into control from private.stripe_runtime_controls where singleton for share;
  if p_environment <> private.stripe_environment_for_mode(control.mode) then
    raise exception 'stripe_environment_mismatch';
  end if;
  if not control.stripe_transfers_enabled or not control.payouts_approved then
    raise exception 'stripe_transfers_disabled';
  end if;
  if p_environment = 'live' and (
    not control.stripe_live_mode_enabled or not control.live_owner_approved
  ) then raise exception 'stripe_live_disabled'; end if;

  select * into contract from public.job_contracts where id = p_contract_id for share;
  if contract.id is null then raise exception 'contract_not_found'; end if;
  select * into payment from private.stripe_job_payment_intents
   where contract_id = contract.id and environment = p_environment
   order by created_at desc limit 1 for update;
  if payment.id is null then raise exception 'payment_intent_not_found'; end if;

  -- Historical mapping is used only to reconcile the exact provider transfer.
  select connected.* into account
    from private.stripe_guardian_recipient_mappings mapping
    join private.stripe_connected_accounts connected
      on connected.id = mapping.connected_account_id
     and connected.user_id = mapping.guardian_user_id
     and connected.environment = mapping.environment
   where mapping.teen_user_id = contract.teen_id
     and mapping.environment = p_environment
   order by mapping.created_at desc
   limit 1;
  if account.id is null then raise exception 'guardian_destination_reconciliation_required'; end if;

  if p_eligibility_path not in ('mutual_completion_confirmed', 'completion_confirmed_after_review', 'completion_without_code_approved', 'partial_completion_approved', 'authorized_safety_exit_payment') then
    raise exception 'invalid_transfer_eligibility_path';
  end if;
  mapped_status := case p_provider_status
    when 'paid' then 'paid'
    when 'failed' then 'failed'
    else 'created'
  end;
  idempotency := p_environment || ':job:' || contract.id::text || ':transfer:1';

  insert into private.stripe_job_transfers(
    payment_intent_id, connected_account_id, environment, amount_cents, currency_code,
    provider_transfer_id, provider_source_charge_id, idempotency_key, eligibility_path,
    status, transferred_at
  ) values (
    payment.id, account.id, p_environment, payment.earnings_amount_cents,
    payment.currency_code, p_provider_transfer_id, payment.provider_charge_id,
    idempotency, p_eligibility_path, mapped_status,
    case when mapped_status in ('created','paid') then now() else null end
  )
  on conflict (payment_intent_id) do update set
    provider_transfer_id = excluded.provider_transfer_id,
    status = excluded.status,
    updated_at = now(),
    transferred_at = coalesce(private.stripe_job_transfers.transferred_at, excluded.transferred_at)
  where private.stripe_job_transfers.provider_transfer_id is null
     or private.stripe_job_transfers.provider_transfer_id = excluded.provider_transfer_id
  returning * into transfer;
  if transfer.id is null then raise exception 'stripe_transfer_reference_conflict'; end if;

  update private.stripe_job_payment_intents
     set status = case when mapped_status = 'failed' then 'transfer_failed' else 'transferred' end,
         updated_at = now()
   where id = payment.id;
  return jsonb_build_object('ok', true, 'transfer_record_id', transfer.id, 'status', transfer.status);
end;
$$;

revoke all on function public.stripe_server_record_transfer(uuid,text,text,text,text)
  from public, anon, authenticated;
grant execute on function public.stripe_server_record_transfer(uuid,text,text,text,text)
  to service_role;
),
  status text not null default 'teen_requested' check (status in ('teen_requested','active','revoked','review_required')),
  teen_requested_at timestamptz not null default now(),
  guardian_accepted_at timestamptz,
  guardian_accepted_by uuid references auth.users(id) on delete restrict,
  revoked_at timestamptz,
  revoked_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint stripe_guardian_payment_authorization_active_check
    check (status <> 'active' or (guardian_accepted_at is not null and revoked_at is null)),
  constraint stripe_guardian_payment_authorization_revoked_check
    check (status <> 'revoked' or revoked_at is not null),
  unique (teen_user_id, guardian_user_id, environment, consent_version)
);

create unique index stripe_guardian_payment_auth_active_teen_env
  on private.stripe_guardian_payment_authorizations(teen_user_id, environment)
  where status = 'active';

create table private.stripe_guardian_recipient_mappings (
  id uuid primary key default gen_random_uuid(),
  teen_user_id uuid not null references auth.users(id) on delete restrict,
  guardian_user_id uuid not null references auth.users(id) on delete restrict,
  connected_account_id uuid not null references private.stripe_connected_accounts(id) on delete restrict,
  authorization_id uuid not null references private.stripe_guardian_payment_authorizations(id) on delete restrict,
  environment text not null check (environment in ('test','live')),
  status text not null default 'active' check (status in ('active','revoked','review_required')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  revoked_at timestamptz,
  unique (teen_user_id, environment),
  check ((status = 'revoked') = (revoked_at is not null))
);

create index stripe_guardian_recipient_account_idx
  on private.stripe_guardian_recipient_mappings(connected_account_id, environment, status);
create index stripe_guardian_recipient_owner_idx
  on private.stripe_guardian_recipient_mappings(guardian_user_id, environment, status);

alter table private.stripe_guardian_payment_authorizations enable row level security;
alter table private.stripe_guardian_payment_authorizations force row level security;
alter table private.stripe_guardian_recipient_mappings enable row level security;
alter table private.stripe_guardian_recipient_mappings force row level security;

revoke all on private.stripe_guardian_payment_authorizations from public, anon, authenticated;
revoke all on private.stripe_guardian_recipient_mappings from public, anon, authenticated;
grant select, insert, update, delete on private.stripe_guardian_payment_authorizations to service_role;
grant select, insert, update, delete on private.stripe_guardian_recipient_mappings to service_role;

-- A teen must initiate payment-specific setup. An active Guardian Mode link alone
-- is not sufficient authorization to create a Stripe account or receive transfers.
create or replace function public.request_stripe_guardian_payment_setup(
  p_guardian_link_id uuid,
  p_environment text default 'test'
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  teen public.profiles%rowtype;
  link public.guardian_links%rowtype;
  control private.stripe_runtime_controls%rowtype;
  auth_record private.stripe_guardian_payment_authorizations%rowtype;
  consent_version constant text := 'mort_guardian_connect_v2_2026-12-05';
begin
  if auth.uid() is null then raise exception 'authentication_required' using errcode = '42501'; end if;
  select * into teen from public.profiles where id = auth.uid();
  if teen.id is null or teen.role <> 'teen' or teen.account_status <> 'active' then
    raise exception 'eligible_teen_required' using errcode = '42501';
  end if;
  if teen.date_of_birth is null
     or date_part('year', age(current_date, teen.date_of_birth)) < 13
     or date_part('year', age(current_date, teen.date_of_birth)) >= 18 then
    raise exception 'teen_age_required' using errcode = '42501';
  end if;
  select * into link from public.guardian_links
   where id = p_guardian_link_id and teen_user_id = auth.uid()
     and status = 'active' and teen_consent_at is not null and guardian_consent_at is not null;
  if link.id is null then raise exception 'active_mutual_guardian_link_required' using errcode = '42501'; end if;

  select * into control from private.stripe_runtime_controls where singleton;
  if p_environment <> private.stripe_environment_for_mode(control.mode) then
    raise exception 'stripe_environment_mismatch';
  end if;
  if not control.stripe_connected_onboarding_enabled or not control.connected_accounts_approved then
    raise exception 'stripe_connected_onboarding_disabled';
  end if;
  if p_environment = 'live' and (not control.stripe_live_mode_enabled or not control.live_owner_approved) then
    raise exception 'stripe_live_disabled';
  end if;
  if p_environment = 'test' and (control.mode <> 'sandbox' or not control.sandbox_provider_qa_approved) then
    raise exception 'sandbox_provider_qa_not_approved';
  end if;

  insert into private.stripe_guardian_payment_authorizations(
    teen_user_id, guardian_user_id, guardian_link_id, environment, consent_version,
    consent_text_sha256, status, teen_requested_at, updated_at
  ) values (
    auth.uid(), link.guardian_user_id, link.id, p_environment, consent_version,
    encode(extensions.digest(convert_to(
      'I confirm I am {teen_name}’s legal guardian and at least 18 years old. I authorize MORT to associate the teen marketplace earnings with a Stripe Express connected account opened in my own legal name. I will provide accurate identity and payout details directly to Stripe and accept the applicable Stripe connected account agreement. I understand Stripe pays out to the bank account attached to my guardian-owned connected account; MORT records the teen marketplace earnings separately, and I am responsible for handling the teen funds in accordance with applicable law. MORT may use this account as the recipient destination for eligible transfers for the teen completed marketplace gigs. This authorization is separate from optional Guardian Mode and may be revoked in MORT, which blocks future transfers but does not reverse transfers already sent.',
      'utf8'
    ), 'sha256'), 'hex'),
    'teen_requested', now(), now()
  )
  on conflict (teen_user_id, guardian_user_id, environment, consent_version)
  do update set status = case
      when private.stripe_guardian_payment_authorizations.status = 'revoked' then 'teen_requested'
      else private.stripe_guardian_payment_authorizations.status end,
    teen_requested_at = case
      when private.stripe_guardian_payment_authorizations.status = 'revoked' then now()
      else private.stripe_guardian_payment_authorizations.teen_requested_at end,
    guardian_accepted_at = case
      when private.stripe_guardian_payment_authorizations.status = 'revoked' then null
      else private.stripe_guardian_payment_authorizations.guardian_accepted_at end,
    guardian_accepted_by = case
      when private.stripe_guardian_payment_authorizations.status = 'revoked' then null
      else private.stripe_guardian_payment_authorizations.guardian_accepted_by end,
    revoked_at = null, revoked_by = null, updated_at = now()
  returning * into auth_record;

  insert into private.stripe_financial_audit_events(
    actor_id, environment, event_type, subject_type, subject_id, field_names
  ) values (
    auth.uid(), p_environment, 'guardian_payment_setup_requested',
    'guardian_payment_authorization', auth_record.id, array['status','teen_requested_at']
  );
  return jsonb_build_object('ok', true, 'authorization_id', auth_record.id,
    'status', auth_record.status, 'consent_version', auth_record.consent_version);
end;
$$;

create or replace function public.accept_stripe_guardian_payment_setup(
  p_authorization_id uuid,
  p_consent_version text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  auth_record private.stripe_guardian_payment_authorizations%rowtype;
  guardian public.profiles%rowtype;
  teen public.profiles%rowtype;
  link public.guardian_links%rowtype;
begin
  if auth.uid() is null then raise exception 'authentication_required' using errcode = '42501'; end if;
  select * into auth_record from private.stripe_guardian_payment_authorizations
   where id = p_authorization_id for update;
  if auth_record.id is null then raise exception 'payment_authorization_not_found'; end if;
  if auth_record.guardian_user_id <> auth.uid() then
    raise exception 'guardian_authorization_actor_required' using errcode = '42501';
  end if;
  if auth_record.consent_version <> p_consent_version then raise exception 'consent_version_mismatch'; end if;
  if auth_record.status <> 'teen_requested' or auth_record.guardian_accepted_at is not null then
    raise exception 'payment_authorization_not_pending';
  end if;

  select * into guardian from public.profiles where id = auth.uid();
  select * into teen from public.profiles where id = auth_record.teen_user_id;
  if guardian.id is null or guardian.role <> 'guardian' or guardian.account_status <> 'active' then
    raise exception 'active_guardian_required' using errcode = '42501';
  end if;
  if guardian.date_of_birth is null or guardian.date_of_birth > (current_date - interval '18 years')::date then
    raise exception 'verified_adult_guardian_required' using errcode = '42501';
  end if;
  if guardian.verification_status <> 'approved'
     or not exists (
       select 1 from public.verification_cases verification
        where verification.user_id = guardian.id
          and verification.verification_type = 'identity'
          and verification.status = 'verified'
          and (verification.expires_at is null or verification.expires_at > now())
     )
     or not exists (
       select 1 from public.verification_cases verification
        where verification.user_id = guardian.id
          and verification.verification_type = 'age'
          and verification.status = 'verified'
          and (verification.expires_at is null or verification.expires_at > now())
     ) then
    raise exception 'verified_guardian_identity_required' using errcode = '42501';
  end if;
  if teen.id is null or teen.role <> 'teen' or teen.account_status <> 'active'
     or teen.date_of_birth is null
     or date_part('year', age(current_date, teen.date_of_birth)) < 13
     or date_part('year', age(current_date, teen.date_of_birth)) >= 18 then
    raise exception 'eligible_teen_required';
  end if;
  select * into link from public.guardian_links
   where id = auth_record.guardian_link_id
     and teen_user_id = auth_record.teen_user_id
     and guardian_user_id = auth.uid()
     and status = 'active'
     and teen_consent_at is not null
     and guardian_consent_at is not null;
  if link.id is null then raise exception 'active_mutual_guardian_link_required'; end if;

  update private.stripe_guardian_payment_authorizations
     set status = 'active', guardian_accepted_at = now(),
         guardian_accepted_by = auth.uid(), updated_at = now()
   where id = auth_record.id
   returning * into auth_record;
  insert into private.stripe_financial_audit_events(
    actor_id, environment, event_type, subject_type, subject_id, field_names
  ) values (
    auth.uid(), auth_record.environment, 'guardian_payment_setup_accepted',
    'guardian_payment_authorization', auth_record.id,
    array['status','guardian_accepted_at','guardian_accepted_by','consent_version','consent_text_sha256']
  );
  return jsonb_build_object('ok', true, 'authorization_id', auth_record.id,
    'status', auth_record.status, 'consent_version', auth_record.consent_version);
end;
$$;

create or replace function public.revoke_stripe_guardian_payment_setup(p_authorization_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare auth_record private.stripe_guardian_payment_authorizations%rowtype;
begin
  if auth.uid() is null then raise exception 'authentication_required' using errcode = '42501'; end if;
  select * into auth_record from private.stripe_guardian_payment_authorizations
   where id = p_authorization_id for update;
  if auth_record.id is null then raise exception 'payment_authorization_not_found'; end if;
  if auth.uid() not in (auth_record.teen_user_id, auth_record.guardian_user_id) then
    raise exception 'payment_authorization_party_required' using errcode = '42501';
  end if;
  update private.stripe_guardian_payment_authorizations
     set status = 'revoked', revoked_at = now(), revoked_by = auth.uid(), updated_at = now()
   where id = auth_record.id;
  update private.stripe_guardian_recipient_mappings
     set status = 'revoked', revoked_at = now(), updated_at = now()
   where authorization_id = auth_record.id and status = 'active';
  insert into private.stripe_financial_audit_events(
    actor_id, environment, event_type, subject_type, subject_id, field_names
  ) values (
    auth.uid(), auth_record.environment, 'guardian_payment_setup_revoked',
    'guardian_payment_authorization', auth_record.id, array['status','revoked_at','revoked_by']
  );
  return jsonb_build_object('ok', true, 'status', 'revoked');
end;
$$;

revoke all on function public.request_stripe_guardian_payment_setup(uuid,text) from public, anon;
revoke all on function public.accept_stripe_guardian_payment_setup(uuid,text) from public, anon;
revoke all on function public.revoke_stripe_guardian_payment_setup(uuid) from public, anon;
grant execute on function public.request_stripe_guardian_payment_setup(uuid,text) to authenticated;
grant execute on function public.accept_stripe_guardian_payment_setup(uuid,text) to authenticated;
grant execute on function public.revoke_stripe_guardian_payment_setup(uuid) to authenticated;

-- Service-only preparation. Stripe account owner is the guardian; the teen ID
-- is only a marketplace beneficiary mapping and never a Stripe legal identity.
create or replace function public.stripe_server_prepare_guardian_connected_account(
  p_guardian_user_id uuid, p_teen_user_id uuid, p_environment text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  guardian public.profiles%rowtype;
  teen public.profiles%rowtype;
  link public.guardian_links%rowtype;
  auth_record private.stripe_guardian_payment_authorizations%rowtype;
  account private.stripe_connected_accounts%rowtype;
  control private.stripe_runtime_controls%rowtype;
begin
  perform private.require_stripe_service_role();
  select * into control from private.stripe_runtime_controls where singleton for share;
  if p_environment is distinct from private.stripe_environment_for_mode(control.mode) then
    raise exception 'stripe_environment_mismatch';
  end if;
  if not control.stripe_connected_onboarding_enabled or not control.connected_accounts_approved then
    raise exception 'stripe_connected_onboarding_disabled';
  end if;
  if p_environment = 'live' and (not control.stripe_live_mode_enabled or not control.live_owner_approved) then
    raise exception 'stripe_live_disabled';
  end if;
  if p_environment = 'test' and (
    control.mode <> 'sandbox' or not control.sandbox_provider_qa_approved
    or control.stripe_live_mode_enabled or control.live_owner_approved
  ) then raise exception 'sandbox_provider_qa_not_approved'; end if;

  select * into guardian from public.profiles where id = p_guardian_user_id;
  select * into teen from public.profiles where id = p_teen_user_id;
  if guardian.id is null or guardian.role <> 'guardian' or guardian.account_status <> 'active' then
    raise exception 'active_guardian_required';
  end if;
  if guardian.date_of_birth is null or guardian.date_of_birth > (current_date - interval '18 years')::date then
    raise exception 'verified_adult_guardian_required';
  end if;
  if guardian.verification_status <> 'approved'
     or not exists (
       select 1 from public.verification_cases verification
        where verification.user_id = guardian.id
          and verification.verification_type = 'identity'
          and verification.status = 'verified'
          and (verification.expires_at is null or verification.expires_at > now())
     )
     or not exists (
       select 1 from public.verification_cases verification
        where verification.user_id = guardian.id
          and verification.verification_type = 'age'
          and verification.status = 'verified'
          and (verification.expires_at is null or verification.expires_at > now())
     ) then raise exception 'verified_guardian_identity_required'; end if;
  if teen.id is null or teen.role <> 'teen' or teen.account_status <> 'active' then
    raise exception 'eligible_teen_required';
  end if;
  if teen.date_of_birth is null
     or date_part('year', age(current_date, teen.date_of_birth)) < 13
     or date_part('year', age(current_date, teen.date_of_birth)) >= 18 then
    raise exception 'teen_age_required';
  end if;
  select * into link from public.guardian_links
   where teen_user_id = p_teen_user_id and guardian_user_id = p_guardian_user_id
     and status = 'active' and teen_consent_at is not null and guardian_consent_at is not null;
  if link.id is null then raise exception 'active_mutual_guardian_link_required'; end if;
  select * into auth_record from private.stripe_guardian_payment_authorizations
   where teen_user_id = p_teen_user_id and guardian_user_id = p_guardian_user_id
     and guardian_link_id = link.id and environment = p_environment
     and status = 'active' and teen_requested_at is not null
     and guardian_accepted_at is not null and revoked_at is null
   order by guardian_accepted_at desc limit 1;
  if auth_record.id is null then raise exception 'payment_specific_guardian_consent_required'; end if;

  if p_environment = 'test' and not exists (
    select 1 from auth.users guardian_auth
    join auth.users teen_auth on teen_auth.id = p_teen_user_id
    where guardian_auth.id = p_guardian_user_id
      and guardian_auth.email_confirmed_at is not null
      and teen_auth.email_confirmed_at is not null
      and lower(split_part(guardian_auth.email, '@', 2)) = 'qa.mortapp.org'
      and lower(split_part(teen_auth.email, '@', 2)) = 'qa.mortapp.org'
  ) then raise exception 'sandbox_test_account_required'; end if;

  -- Do not share one guardian-owned Stripe account across multiple teen
  -- providers until Stripe has explicitly approved that exact arrangement.
  if exists (
    select 1 from private.stripe_guardian_recipient_mappings mapping
     where mapping.guardian_user_id = p_guardian_user_id
       and mapping.environment = p_environment
       and mapping.teen_user_id <> p_teen_user_id
  ) then raise exception 'guardian_multi_teen_account_mapping_not_approved'; end if;

  select * into account from private.stripe_connected_accounts
   where user_id = p_guardian_user_id and environment = p_environment;
  return jsonb_build_object(
    'ok', true, 'existing', account.id is not null,
    'provider_account_id', account.provider_account_id,
    'connected_account_record_id', account.id,
    'guardian_user_id', p_guardian_user_id,
    'teen_user_id', p_teen_user_id,
    'authorization_id', auth_record.id,
    'environment', p_environment
  );
end;
$$;

create or replace function public.stripe_server_record_guardian_connected_account(
  p_guardian_user_id uuid, p_teen_user_id uuid, p_environment text,
  p_provider_account_id text, p_country text default 'US',
  p_default_currency text default 'USD'
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  prepared jsonb;
  account private.stripe_connected_accounts%rowtype;
  auth_record private.stripe_guardian_payment_authorizations%rowtype;
  mapping private.stripe_guardian_recipient_mappings%rowtype;
begin
  perform private.require_stripe_service_role();
  prepared := public.stripe_server_prepare_guardian_connected_account(
    p_guardian_user_id, p_teen_user_id, p_environment
  );
  if p_provider_account_id is null or p_provider_account_id !~ '^acct_[A-Za-z0-9]+$' then
    raise exception 'provider_account_reference_required';
  end if;
  if prepared->>'existing' = 'true'
     and prepared->>'provider_account_id' is distinct from p_provider_account_id then
    raise exception 'guardian_connected_account_reference_conflict';
  end if;

  insert into private.stripe_connected_accounts(
    user_id, environment, provider_account_id, country, default_currency
  ) values (
    p_guardian_user_id, p_environment, p_provider_account_id,
    upper(p_country), upper(p_default_currency)
  )
  on conflict (user_id, environment) do update
    set updated_at = now()
    where private.stripe_connected_accounts.provider_account_id = excluded.provider_account_id
  returning * into account;
  if account.id is null then raise exception 'guardian_connected_account_reference_conflict'; end if;

  select * into auth_record from private.stripe_guardian_payment_authorizations
   where id = (prepared->>'authorization_id')::uuid and status = 'active' for share;
  if auth_record.id is null then raise exception 'payment_specific_guardian_consent_required'; end if;

  insert into private.stripe_guardian_recipient_mappings(
    teen_user_id, guardian_user_id, connected_account_id, authorization_id, environment, status
  ) values (
    p_teen_user_id, p_guardian_user_id, account.id, auth_record.id, p_environment, 'active'
  )
  on conflict (teen_user_id, environment) do update
    set guardian_user_id = excluded.guardian_user_id,
        connected_account_id = excluded.connected_account_id,
        authorization_id = excluded.authorization_id,
        status = 'active', revoked_at = null, updated_at = now()
    where private.stripe_guardian_recipient_mappings.status = 'revoked'
       or (private.stripe_guardian_recipient_mappings.guardian_user_id = excluded.guardian_user_id
           and private.stripe_guardian_recipient_mappings.connected_account_id = excluded.connected_account_id)
  returning * into mapping;
  if mapping.id is null then raise exception 'active_recipient_mapping_conflict'; end if;

  insert into private.stripe_financial_audit_events(
    actor_id, environment, event_type, subject_type, subject_id, field_names
  ) values (
    p_guardian_user_id, p_environment, 'guardian_owned_connected_account_recorded',
    'connected_account', account.id,
    array['guardian_user_id','teen_user_id','provider_account_id','authorization_id']
  );
  return jsonb_build_object('ok', true, 'connected_account_record_id', account.id,
    'recipient_mapping_id', mapping.id, 'guardian_user_id', p_guardian_user_id,
    'teen_user_id', p_teen_user_id);
end;
$$;

create or replace function public.stripe_server_prepare_connected_account(
  p_user_id uuid, p_environment text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform private.require_stripe_service_role();
  raise exception 'guardian_owned_connect_required';
end;
$$;

revoke all on function public.stripe_server_prepare_guardian_connected_account(uuid,uuid,text)
  from public, anon, authenticated;
revoke all on function public.stripe_server_record_guardian_connected_account(uuid,uuid,text,text,text,text)
  from public, anon, authenticated;
revoke all on function public.stripe_server_prepare_connected_account(uuid,text)
  from public, anon, authenticated;
grant execute on function public.stripe_server_prepare_guardian_connected_account(uuid,uuid,text)
  to service_role;
grant execute on function public.stripe_server_record_guardian_connected_account(uuid,uuid,text,text,text,text)
  to service_role;
grant execute on function public.stripe_server_prepare_connected_account(uuid,text)
  to service_role;

-- A transfer can only resolve to a guardian-owned account through the current
-- payment-specific consent mapping and a still-active mutually-consented link.
create or replace function private.stripe_connected_account_for_teen(
  p_teen_user_id uuid, p_environment text
)
returns private.stripe_connected_accounts
language plpgsql
stable
security definer
set search_path = ''
as $$
declare account private.stripe_connected_accounts%rowtype;
begin
  perform private.require_stripe_service_role();
  select connected.* into account
    from private.stripe_guardian_recipient_mappings mapping
    join private.stripe_connected_accounts connected
      on connected.id = mapping.connected_account_id
     and connected.user_id = mapping.guardian_user_id
     and connected.environment = mapping.environment
    join private.stripe_guardian_payment_authorizations authorization
      on authorization.id = mapping.authorization_id
     and authorization.teen_user_id = mapping.teen_user_id
     and authorization.guardian_user_id = mapping.guardian_user_id
     and authorization.environment = mapping.environment
     and authorization.status = 'active'
     and authorization.guardian_accepted_at is not null
     and authorization.revoked_at is null
    join public.guardian_links link
      on link.id = authorization.guardian_link_id
     and link.teen_user_id = mapping.teen_user_id
     and link.guardian_user_id = mapping.guardian_user_id
     and link.status = 'active'
     and link.teen_consent_at is not null
     and link.guardian_consent_at is not null
    join public.profiles guardian
      on guardian.id = mapping.guardian_user_id
     and guardian.role = 'guardian'
     and guardian.account_status = 'active'
     and guardian.verification_status = 'approved'
     and guardian.date_of_birth <= (current_date - interval '18 years')::date
    join public.profiles teen
      on teen.id = mapping.teen_user_id
     and teen.role = 'teen'
     and teen.account_status = 'active'
     and teen.date_of_birth > (current_date - interval '18 years')::date
     and teen.date_of_birth <= (current_date - interval '13 years')::date
   where mapping.teen_user_id = p_teen_user_id
     and mapping.environment = p_environment
     and mapping.status = 'active'
     and mapping.revoked_at is null
     and exists (
       select 1 from public.verification_cases verification
        where verification.user_id = guardian.id
          and verification.verification_type = 'identity'
          and verification.status = 'verified'
          and (verification.expires_at is null or verification.expires_at > now())
     )
     and exists (
       select 1 from public.verification_cases verification
        where verification.user_id = guardian.id
          and verification.verification_type = 'age'
          and verification.status = 'verified'
          and (verification.expires_at is null or verification.expires_at > now())
     )
   limit 1;
  return account;
end;
$$;
revoke all on function private.stripe_connected_account_for_teen(uuid,text) from public, anon, authenticated;
grant execute on function private.stripe_connected_account_for_teen(uuid,text) to service_role;

-- Settlement and tip transfer preparation now resolve the teen's approved
-- recipient mapping instead of looking for a teen-owned Stripe account.
create or replace function public.stripe_server_prepare_settlement_transfer_v1(
  p_payment_intent_id uuid, p_environment text, p_eligibility_path text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  payment private.stripe_job_payment_intents%rowtype;
  settlement private.stripe_job_settlements%rowtype;
  account private.stripe_connected_accounts%rowtype;
  transfer private.stripe_job_transfers%rowtype;
begin
  perform private.require_stripe_service_role();
  select * into payment from private.stripe_job_payment_intents
   where id = p_payment_intent_id and environment = p_environment for share;
  if payment.id is null then raise exception 'payment_intent_not_found'; end if;
  if payment.normalized_state <> 'SUCCEEDED' then raise exception 'provider_confirmed_funding_required'; end if;
  select * into settlement from private.stripe_job_settlements where payment_intent_id = payment.id;
  if settlement.id is null then raise exception 'finalized_settlement_required'; end if;
  if settlement.compensated_base_cents <= 0 then raise exception 'positive_compensation_required'; end if;

  account := private.stripe_connected_account_for_teen(payment.teen_id, p_environment);
  if account.id is null or account.onboarding_status <> 'complete'
     or not account.details_submitted or not account.payouts_enabled
     or account.transfers_capability_status <> 'active'
     or account.requirements_status <> 'satisfied'
  then raise exception 'connected_account_not_ready'; end if;

  select * into transfer from private.stripe_job_transfers
   where payment_intent_id = payment.id for update;
  if transfer.id is not null then
    return jsonb_build_object('ok', true, 'existing', true,
      'transfer_record_id', transfer.id, 'provider_transfer_id', transfer.provider_transfer_id,
      'status', transfer.status, 'amount_cents', transfer.amount_cents,
      'currency_code', transfer.currency_code,
      'provider_connected_account_id', account.provider_account_id,
      'provider_source_charge_id', transfer.provider_source_charge_id,
      'transfer_group', payment.transfer_group, 'idempotency_key', transfer.idempotency_key);
  end if;

  insert into private.stripe_job_transfers(
    payment_intent_id, connected_account_id, environment, amount_cents,
    currency_code, provider_source_charge_id, idempotency_key, eligibility_path, status
  ) values (
    payment.id, account.id, p_environment, settlement.compensated_base_cents,
    payment.currency_code, payment.provider_charge_id,
    p_environment || ':settlement-transfer:' || settlement.id::text,
    p_eligibility_path, 'pending'
  ) returning * into transfer;

  return jsonb_build_object('ok', true, 'existing', false,
    'transfer_record_id', transfer.id, 'amount_cents', transfer.amount_cents,
    'currency_code', transfer.currency_code,
    'provider_connected_account_id', account.provider_account_id,
    'provider_source_charge_id', transfer.provider_source_charge_id,
    'transfer_group', payment.transfer_group, 'idempotency_key', transfer.idempotency_key);
end;
$$;

create or replace function public.stripe_server_prepare_tip_transfer_v1(
  p_tip_attempt_id uuid, p_environment text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  tip private.stripe_tip_attempts%rowtype;
  account private.stripe_connected_accounts%rowtype;
  transfer private.stripe_tip_transfers%rowtype;
begin
  perform private.require_stripe_service_role();
  select * into tip from private.stripe_tip_attempts
   where id = p_tip_attempt_id and environment = p_environment for share;
  if tip.id is null then raise exception 'tip_attempt_not_found'; end if;
  if tip.normalized_state <> 'SUCCEEDED' then raise exception 'tip_provider_confirmation_required'; end if;
  account := private.stripe_connected_account_for_teen(tip.worker_id, p_environment);
  if account.id is null or account.onboarding_status <> 'complete'
     or not account.payouts_enabled or account.transfers_capability_status <> 'active'
     or account.requirements_status <> 'satisfied'
  then raise exception 'connected_account_not_ready'; end if;
  select * into transfer from private.stripe_tip_transfers
   where tip_attempt_id = tip.id for update;
  if transfer.id is not null then
    return jsonb_build_object('ok', true, 'existing', true,
      'tip_transfer_id', transfer.id, 'provider_transfer_id', transfer.provider_transfer_id,
      'status', transfer.status);
  end if;
  insert into private.stripe_tip_transfers(
    tip_attempt_id, connected_account_id, environment, amount_cents,
    currency_code, idempotency_key
  ) values (
    tip.id, account.id, p_environment, tip.teen_amount_cents, tip.currency_code,
    p_environment || ':tip-transfer:' || tip.id::text
  ) returning * into transfer;
  return jsonb_build_object('ok', true, 'existing', false,
    'tip_transfer_id', transfer.id, 'amount_cents', transfer.amount_cents,
    'currency_code', transfer.currency_code,
    'provider_connected_account_id', account.provider_account_id,
    'provider_source_charge_id', null, 'idempotency_key', transfer.idempotency_key);
end;
$$;

revoke all on function public.stripe_server_prepare_settlement_transfer_v1(uuid,text,text)
  from public, anon, authenticated;
revoke all on function public.stripe_server_prepare_tip_transfer_v1(uuid,text)
  from public, anon, authenticated;
grant execute on function public.stripe_server_prepare_settlement_transfer_v1(uuid,text,text)
  to service_role;
grant execute on function public.stripe_server_prepare_tip_transfer_v1(uuid,text)
  to service_role;

create or replace function public.stripe_server_prepare_transfer(
  p_contract_id uuid, p_environment text, p_eligibility_path text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  control private.stripe_runtime_controls%rowtype;
  contract public.job_contracts%rowtype;
  payment private.stripe_job_payment_intents%rowtype;
  account private.stripe_connected_accounts%rowtype;
  existing private.stripe_job_transfers%rowtype;
  active_dispute boolean;
  active_nonpayment_dispute boolean;
  idem text;
begin
  perform private.require_stripe_service_role();
  select * into control from private.stripe_runtime_controls where singleton for share;
  if p_environment <> private.stripe_environment_for_mode(control.mode) then raise exception 'stripe_environment_mismatch'; end if;
  if not control.stripe_transfers_enabled or not control.payouts_approved then raise exception 'stripe_transfers_disabled'; end if;
  if p_environment = 'live' and (not control.stripe_live_mode_enabled or not control.live_owner_approved) then raise exception 'stripe_live_disabled'; end if;
  if p_eligibility_path not in ('mutual_completion_confirmed', 'completion_confirmed_after_review', 'completion_without_code_approved', 'partial_completion_approved', 'authorized_safety_exit_payment') then raise exception 'invalid_transfer_eligibility_path'; end if;
  select * into contract from public.job_contracts where id = p_contract_id for share;
  if contract.id is null or contract.status <> 'completed' then raise exception 'completed_contract_required'; end if;
  select * into payment from private.stripe_job_payment_intents
    where contract_id = contract.id and environment = p_environment order by created_at desc limit 1 for update;
  if payment.id is null or payment.status <> 'funded' or payment.provider_charge_id is null then raise exception 'funded_payment_required'; end if;

  account := private.stripe_connected_account_for_teen(contract.teen_id, p_environment);
  if account.id is null or not account.payouts_enabled
     or account.transfers_capability_status <> 'active'
     or account.onboarding_status <> 'complete'
     or account.requirements_status <> 'satisfied'
  then raise exception 'eligible_guardian_connected_account_required'; end if;

  select exists(select 1 from private.stripe_job_disputes dispute
    where dispute.payment_intent_id = payment.id and dispute.status not in ('won', 'closed'))
    into active_dispute;
  select exists(select 1 from public.payment_disputes dispute
    where dispute.contract_id = contract.id and dispute.status not in ('resolved', 'closed', 'dismissed'))
    into active_nonpayment_dispute;
  if active_dispute or active_nonpayment_dispute then raise exception 'active_dispute_blocks_transfer'; end if;
  if exists(select 1 from private.stripe_job_refunds refund
    where refund.payment_intent_id = payment.id and refund.status = 'succeeded')
  then raise exception 'refund_blocks_transfer'; end if;

  select * into existing from private.stripe_job_transfers where payment_intent_id = payment.id;
  idem := p_environment || ':job:' || contract.id::text || ':transfer:1';
  return jsonb_build_object(
    'ok', true, 'existing', existing.id is not null, 'transfer_record_id', existing.id,
    'provider_transfer_id', existing.provider_transfer_id,
    'payment_record_id', payment.id, 'provider_source_charge_id', payment.provider_charge_id,
    'provider_connected_account_id', account.provider_account_id,
    'guardian_user_id', account.user_id, 'teen_user_id', contract.teen_id,
    'amount_cents', payment.earnings_amount_cents, 'currency_code', payment.currency_code,
    'transfer_group', payment.transfer_group, 'idempotency_key', idem,
    'eligibility_path', p_eligibility_path
  );
end;
$$;

revoke all on function public.stripe_server_prepare_transfer(uuid,text,text)
  from public, anon, authenticated;
grant execute on function public.stripe_server_prepare_transfer(uuid,text,text)
  to service_role;

-- Teen-facing status is deliberately read-only and omits guardian KYC/bank data.
create or replace function public.get_my_stripe_recipient_status()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  teen_id uuid := auth.uid();
  v_environment text;
  authorization private.stripe_guardian_payment_authorizations%rowtype;
  mapping private.stripe_guardian_recipient_mappings%rowtype;
  account private.stripe_connected_accounts%rowtype;
begin
  if teen_id is null then raise exception 'authentication_required' using errcode = '42501'; end if;
  if not exists (select 1 from public.profiles where id = teen_id and role = 'teen') then
    raise exception 'teen_account_required' using errcode = '42501';
  end if;
  select private.stripe_environment_for_mode(mode) into v_environment
    from private.stripe_runtime_controls where singleton;
  select * into authorization from private.stripe_guardian_payment_authorizations
   where teen_user_id = teen_id and private.stripe_guardian_payment_authorizations.environment = v_environment
   order by created_at desc limit 1;
  select * into mapping from private.stripe_guardian_recipient_mappings
   where teen_user_id = teen_id and private.stripe_guardian_recipient_mappings.environment = v_environment and status = 'active'
     and revoked_at is null;
  if mapping.id is not null then
    select * into account from private.stripe_connected_accounts
     where id = mapping.connected_account_id and user_id = mapping.guardian_user_id
       and environment = mapping.environment;
  end if;
  return jsonb_build_object(
    'status', case
      when mapping.id is not null and account.id is not null and not exists (
        select 1 from public.profiles guardian
         where guardian.id = mapping.guardian_user_id
           and guardian.role = 'guardian' and guardian.account_status = 'active'
           and guardian.verification_status = 'approved'
           and guardian.date_of_birth <= (current_date - interval '18 years')::date
           and exists (
             select 1 from public.verification_cases verification
              where verification.user_id = guardian.id
                and verification.verification_type = 'identity'
                and verification.status = 'verified'
                and (verification.expires_at is null or verification.expires_at > now())
           )
           and exists (
             select 1 from public.verification_cases verification
              where verification.user_id = guardian.id
                and verification.verification_type = 'age'
                and verification.status = 'verified'
                and (verification.expires_at is null or verification.expires_at > now())
           )
      ) then 'review_required'
      when mapping.id is not null and account.id is not null then account.onboarding_status
      when authorization.status = 'teen_requested' then 'guardian_consent_pending'
      when authorization.status = 'revoked' then 'revoked'
      when authorization.status = 'review_required' then 'review_required'
      else 'not_started' end,
    'payment_authorization_status', authorization.status,
    'authorization_id', authorization.id,
    'guardian_consent_pending', authorization.status = 'teen_requested',
    'recipient_ready', coalesce(
      account.onboarding_status = 'complete'
      and account.details_submitted
      and account.payouts_enabled
      and account.transfers_capability_status = 'active'
      and account.requirements_status = 'satisfied'
      and exists (
        select 1 from public.profiles guardian
         where guardian.id = mapping.guardian_user_id
           and guardian.role = 'guardian' and guardian.account_status = 'active'
           and guardian.verification_status = 'approved'
           and guardian.date_of_birth <= (current_date - interval '18 years')::date
           and exists (
             select 1 from public.verification_cases verification
              where verification.user_id = guardian.id
                and verification.verification_type = 'identity'
                and verification.status = 'verified'
                and (verification.expires_at is null or verification.expires_at > now())
           )
           and exists (
             select 1 from public.verification_cases verification
              where verification.user_id = guardian.id
                and verification.verification_type = 'age'
                and verification.status = 'verified'
                and (verification.expires_at is null or verification.expires_at > now())
           )
      )
      and exists (
        select 1 from public.profiles teen
         where teen.id = mapping.teen_user_id
           and teen.role = 'teen' and teen.account_status = 'active'
           and teen.date_of_birth > (current_date - interval '18 years')::date
           and teen.date_of_birth <= (current_date - interval '13 years')::date
      ), false
    ),
    'provider', 'stripe'
  );
end;
$$;

create or replace function public.get_my_pending_stripe_guardian_payment_setups()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare guardian_id uuid := auth.uid(); result jsonb;
begin
  if guardian_id is null then raise exception 'authentication_required' using errcode = '42501'; end if;
  if not exists (
    select 1 from public.profiles
     where id = guardian_id and role = 'guardian' and account_status = 'active'
       and verification_status = 'approved'
       and date_of_birth is not null
       and date_of_birth <= (current_date - interval '18 years')::date
  ) or not exists (
    select 1 from public.verification_cases verification
     where verification.user_id = guardian_id
       and verification.verification_type = 'identity'
       and verification.status = 'verified'
       and (verification.expires_at is null or verification.expires_at > now())
  ) or not exists (
    select 1 from public.verification_cases verification
     where verification.user_id = guardian_id
       and verification.verification_type = 'age'
       and verification.status = 'verified'
       and (verification.expires_at is null or verification.expires_at > now())
  ) then raise exception 'verified_adult_guardian_required' using errcode = '42501'; end if;

  select coalesce(jsonb_agg(jsonb_build_object(
    'authorization_id', authorization.id,
    'teen_user_id', teen.id,
    'teen_display_name', coalesce(nullif(btrim(teen.display_name), ''), 'MORT teen'),
    'consent_version', authorization.consent_version,
    'needs_consent', authorization.status = 'teen_requested',
    'recipient_ready', exists (
      select 1
        from private.stripe_guardian_recipient_mappings mapping
        join private.stripe_connected_accounts connected
          on connected.id = mapping.connected_account_id
         and connected.user_id = guardian_id
         and connected.environment = mapping.environment
       where mapping.authorization_id = authorization.id
         and mapping.status = 'active'
         and mapping.revoked_at is null
         and connected.onboarding_status = 'complete'
         and connected.details_submitted
         and connected.payouts_enabled
         and connected.transfers_capability_status = 'active'
         and connected.requirements_status = 'satisfied'
    ),
    'requested_at', authorization.teen_requested_at
  ) order by authorization.teen_requested_at), '[]'::jsonb)
  into result
  from private.stripe_guardian_payment_authorizations authorization
  join public.profiles teen on teen.id = authorization.teen_user_id
  join public.guardian_links link
    on link.id = authorization.guardian_link_id
   and link.teen_user_id = authorization.teen_user_id
   and link.guardian_user_id = guardian_id
   and link.status = 'active'
   and link.teen_consent_at is not null
   and link.guardian_consent_at is not null
  where authorization.guardian_user_id = guardian_id
    and authorization.status in ('teen_requested','active')
    and authorization.revoked_at is null
    and authorization.environment = (
      select private.stripe_environment_for_mode(mode)
      from private.stripe_runtime_controls where singleton
    );
  return jsonb_build_object('ok', true, 'pending', result);
end;
$$;

revoke all on function public.get_my_stripe_recipient_status() from public, anon;
revoke all on function public.get_my_pending_stripe_guardian_payment_setups() from public, anon;
grant execute on function public.get_my_stripe_recipient_status() to authenticated;
grant execute on function public.get_my_pending_stripe_guardian_payment_setups() to authenticated;

create or replace function public.get_my_stripe_guardian_payment_setup_options()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare result jsonb;
begin
  if auth.uid() is null then raise exception 'authentication_required' using errcode = '42501'; end if;
  if not exists (select 1 from public.profiles where id = auth.uid() and role = 'teen' and account_status = 'active') then
    raise exception 'teen_account_required' using errcode = '42501';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object(
    'guardian_link_id', link.id,
    'guardian_user_id', link.guardian_user_id,
    'guardian_display_name', coalesce(nullif(btrim(guardian.display_name), ''), 'Guardian')
  ) order by link.created_at), '[]'::jsonb)
  into result
  from public.guardian_links link
  join public.profiles guardian on guardian.id = link.guardian_user_id
  where link.teen_user_id = auth.uid()
    and link.status = 'active'
    and link.teen_consent_at is not null
    and link.guardian_consent_at is not null
    and guardian.role = 'guardian'
    and guardian.account_status = 'active';
  return jsonb_build_object('ok', true, 'guardians', result);
end;
$$;
revoke all on function public.get_my_stripe_guardian_payment_setup_options() from public, anon;
grant execute on function public.get_my_stripe_guardian_payment_setup_options() to authenticated;


-- Funding quotes must evaluate the currently authorized guardian-owned account.
create or replace function public.stripe_server_create_job_funding_quote_v1(
  p_payer_id uuid,
  p_contract_id uuid,
  p_request_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_now timestamptz := clock_timestamp();
  v_control private.stripe_runtime_controls%rowtype;
  v_environment text;
  v_contract public.job_contracts%rowtype;
  v_job public.jobs%rowtype;
  v_obligation public.job_payment_obligations%rowtype;
  v_payer public.profiles%rowtype;
  v_worker public.profiles%rowtype;
  v_fee_policy private.stripe_financial_policy_versions%rowtype;
  v_fair record;
  v_account private.stripe_connected_accounts%rowtype;
  v_readiness text;
  v_fee integer;
  v_request_hash text;
  v_existing private.stripe_job_funding_quotes%rowtype;
  v_quote private.stripe_job_funding_quotes%rowtype;
  v_quote_id uuid := gen_random_uuid();
  v_superseded_id uuid;
begin
  perform private.require_stripe_service_role();
  if p_payer_id is null or p_contract_id is null or p_request_id is null then
    raise exception 'funding_quote_identifiers_required';
  end if;
  select * into v_control from private.stripe_runtime_controls where singleton for share;
  v_environment := private.stripe_environment_for_mode(v_control.mode);
  if v_environment is null then raise exception 'stripe_mode_disabled'; end if;
  if not v_control.stripe_payments_enabled or not v_control.stripe_job_funding_enabled then
    raise exception 'stripe_job_funding_disabled';
  end if;
  if v_environment = 'live' and (
    not v_control.stripe_live_mode_enabled or not v_control.live_owner_approved
  ) then
    raise exception 'stripe_live_disabled';
  end if;

  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
    v_environment || ':' || p_payer_id::text || ':' || p_contract_id::text, 0
  ));
  v_request_hash := encode(extensions.digest(
    convert_to(jsonb_build_object('contract_id', p_contract_id)::text, 'utf8'), 'sha256'
  ), 'hex');
  select * into v_existing
  from private.stripe_job_funding_quotes
  where environment = v_environment and payer_id = p_payer_id and request_id = p_request_id;
  if v_existing.id is not null then
    if v_existing.request_payload_sha256 <> v_request_hash then
      raise exception 'funding_quote_request_conflict';
    end if;
    return private.job_funding_quote_dto_v1(v_existing) || jsonb_build_object('idempotent', true);
  end if;

  select * into v_contract from public.job_contracts where id = p_contract_id for share;
  if v_contract.id is null or v_contract.adult_id is null or v_contract.adult_id <> p_payer_id then
    raise exception 'adult_contract_party_required' using errcode = '42501';
  end if;
  if v_contract.status <> 'active' or v_contract.active_version_id is null then
    raise exception 'active_contract_required';
  end if;
  select * into v_job from public.jobs where id = v_contract.job_id for share;
  if v_job.id is null or v_job.poster_id <> p_payer_id then
    raise exception 'fundable_job_required';
  end if;
  select * into v_payer from public.profiles where id = v_contract.adult_id;
  select * into v_worker from public.profiles where id = v_contract.teen_id;
  if v_payer.id is null or v_worker.id is null
     or v_payer.role <> 'adult' or v_worker.role <> 'teen'
     or v_payer.account_status <> 'active' or v_worker.account_status <> 'active' then
    raise exception 'eligible_contract_parties_required';
  end if;
  if v_environment = 'test' and (not v_payer.is_test_account or not v_worker.is_test_account) then
    raise exception 'sandbox_test_contract_required';
  end if;
  select * into v_obligation
  from public.job_payment_obligations
  where contract_id = v_contract.id
    and contract_version_id = v_contract.active_version_id
  for share;
  if v_obligation.id is null or v_obligation.amount_cents <= 0
     or v_obligation.obligated_poster_id <> p_payer_id
     or v_obligation.worker_id <> v_contract.teen_id then
    raise exception 'fundable_obligation_required';
  end if;
  if v_obligation.currency_code <> v_control.currency_code then
    raise exception 'funding_quote_currency_mismatch';
  end if;

  select * into v_fee_policy
  from private.resolve_financial_policy_v1(
    v_environment, 'service_fee', v_obligation.currency_code, 'global', v_now
  );
  if v_fee_policy.id is null then raise exception 'service_fee_policy_missing'; end if;
  select * into v_fair
  from private.evaluate_fair_pay_v1(
    v_obligation.amount_cents, v_environment, v_obligation.currency_code,
    v_job.category, v_now
  );
  if not v_fair.may_continue then raise exception 'fair_pay_rejected'; end if;

  v_fee := private.calculate_mort_service_fee_v1(v_obligation.amount_cents, v_fee_policy.id);
  if v_obligation.amount_cents + v_fee > 100000000 then
    raise exception 'payment_amount_limit_exceeded';
  end if;

  v_account := private.stripe_connected_account_for_teen(v_contract.teen_id, v_environment);
  v_readiness := case
    when v_account.id is null then 'NOT_STARTED'
    when v_account.onboarding_status in ('restricted', 'disconnected')
      or v_account.requirements_status = 'restricted' then 'RESTRICTED'
    when v_account.onboarding_status = 'action_required'
      or v_account.requirements_status in ('currently_due', 'past_due') then 'ACTION_REQUIRED'
    when v_account.onboarding_status = 'complete'
      and v_account.details_submitted and v_account.payouts_enabled
      and v_account.transfers_capability_status = 'active'
      and v_account.requirements_status = 'satisfied'
      and v_account.guardian_requirement_status = 'provider_managed_satisfied'
      then 'READY_FOR_TRANSFER'
    else 'PENDING'
  end;

  update private.stripe_job_funding_quotes
  set state = 'EXPIRED', expired_at = v_now
  where environment = v_environment
    and payer_id = p_payer_id
    and contract_version_id = v_contract.active_version_id
    and state = 'ACTIVE'
    and expires_at <= v_now;

  update private.stripe_job_funding_quotes
  set state = 'SUPERSEDED', superseded_at = v_now
  where environment = v_environment
    and payer_id = p_payer_id
    and contract_version_id = v_contract.active_version_id
    and state = 'ACTIVE'
  returning id into v_superseded_id;

  insert into private.stripe_job_funding_quotes (
    id, environment, payer_id, worker_id, job_id, contract_id,
    contract_version_id, obligation_id, base_pay_cents, service_fee_cents,
    authoritative_total_cents, currency_code, financial_policy_version_id,
    fair_pay_policy_version_id, fair_pay_decision, connected_account_id,
    connected_account_readiness, payment_eligibility, provider_availability,
    request_id, request_payload_sha256, state, created_at, expires_at
  ) values (
    v_quote_id, v_environment, p_payer_id, v_contract.teen_id, v_contract.job_id,
    v_contract.id, v_contract.active_version_id, v_obligation.id,
    v_obligation.amount_cents, v_fee, v_obligation.amount_cents + v_fee,
    v_obligation.currency_code, v_fee_policy.id, v_fair.policy_version_id,
    v_fair.decision, v_account.id, v_readiness,
    v_readiness = 'READY_FOR_TRANSFER', 'NOT_CHECKED', p_request_id,
    v_request_hash, 'ACTIVE', v_now,
    v_now + pg_catalog.make_interval(secs => v_fee_policy.quote_ttl_seconds)
  ) returning * into v_quote;

  if v_superseded_id is not null then
    update private.stripe_job_funding_quotes
    set superseded_by_quote_id = v_quote.id
    where id = v_superseded_id;
  end if;
  return private.job_funding_quote_dto_v1(v_quote) || jsonb_build_object('idempotent', false);
end;
$$;

-- Financial operations require an active teen-to-guardian mapping before an
-- execution claim is issued.
create or replace function public.stripe_server_load_resolution_for_execution(
  p_actor_id uuid,
  p_resolution_id uuid,
  p_environment text,
  p_request_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_control private.stripe_runtime_controls%rowtype;
  v_resolution private.stripe_payment_resolutions%rowtype;
  v_payment private.stripe_job_payment_intents%rowtype;
  v_account private.stripe_connected_accounts%rowtype;
begin
  perform private.require_stripe_service_role();
  if not private.has_stripe_financial_role(p_actor_id, array['payment_operations']) then raise exception 'payment_operations_role_required'; end if;
  select * into v_control from private.stripe_runtime_controls where singleton for share;
  if p_environment <> private.stripe_environment_for_mode(v_control.mode) or p_environment <> 'test' then raise exception 'stripe_live_disabled'; end if;
  if not v_control.stripe_transfers_enabled or not v_control.payouts_approved then raise exception 'stripe_transfers_disabled'; end if;
  select * into v_resolution from private.stripe_payment_resolutions where id = p_resolution_id and environment = p_environment for update;
  if v_resolution.id is null then raise exception 'payment_resolution_not_found'; end if;
  if v_resolution.reviewer_id = p_actor_id then raise exception 'reviewer_financial_operator_separation_required'; end if;
  if v_resolution.status = 'completed' then
    return jsonb_build_object('ok', true, 'replayed', true, 'resolution_id', v_resolution.id, 'status', v_resolution.status);
  end if;
  if v_resolution.status not in ('reviewed_pending_financial_execution', 'financial_execution_started', 'provider_processing') then raise exception 'payment_resolution_not_executable'; end if;
  if v_resolution.execution_request_id is not null and v_resolution.execution_request_id <> p_request_id then raise exception 'resolution_execution_already_claimed'; end if;
  if v_resolution.refund_amount_cents > 0 and not v_control.stripe_refunds_enabled then raise exception 'stripe_refunds_disabled'; end if;
  if v_resolution.dispute_id is not null and exists (
    select 1 from public.payment_disputes dispute where dispute.id = v_resolution.dispute_id and dispute.status not in ('resolved_payment_recommended', 'resolved_partial_payment_recommended')
  ) then raise exception 'resolution_changed_or_reopened'; end if;
  select * into v_payment from private.stripe_job_payment_intents where id = v_resolution.payment_intent_id for update;
  if v_payment.status not in ('funded', 'disputed', 'transfer_pending') then raise exception 'payment_state_blocks_resolution'; end if;
  v_account := private.stripe_connected_account_for_teen(v_payment.teen_id, p_environment);
  if v_account.id is not null and (
    v_account.onboarding_status <> 'complete' or not v_account.payouts_enabled
    or v_account.transfers_capability_status <> 'active'
    or v_account.requirements_status <> 'satisfied'
  ) then v_account := null; end if;
  if v_account.id is null then raise exception 'eligible_connected_account_required'; end if;
  update private.stripe_payment_resolutions set
    status = 'financial_execution_started', financial_operator_id = p_actor_id,
    execution_request_id = p_request_id, updated_at = now()
  where id = v_resolution.id returning * into v_resolution;
  insert into private.stripe_financial_audit_events(actor_id, environment, event_type, subject_type, subject_id, safe_reason_code, field_names)
  values (p_actor_id, p_environment, 'resolution_execution_claimed', 'stripe_payment_resolution', v_resolution.id, 'server_resolution_loaded', array['financial_operator_id', 'execution_request_id']);
  return jsonb_build_object(
    'ok', true, 'replayed', false, 'resolution_id', v_resolution.id,
    'transfer_amount_cents', v_resolution.transfer_amount_cents,
    'refund_amount_cents', v_resolution.refund_amount_cents,
    'currency_code', v_resolution.currency_code,
    'provider_connected_account_id', v_account.provider_account_id,
    'provider_source_charge_id', v_payment.provider_charge_id,
    'provider_payment_intent_id', v_payment.provider_payment_intent_id,
    'transfer_idempotency_key', v_resolution.transfer_idempotency_key,
    'refund_idempotency_key', v_resolution.refund_idempotency_key
  );
end;
$$;

-- Provider results must remain reconcilable against the historical destination
-- even if a guardian revokes authorization after a transfer has already started.
create or replace function public.stripe_server_record_resolution_result(
  p_resolution_id uuid,
  p_environment text,
  p_provider_transfer_id text,
  p_provider_refund_id text,
  p_provider_status text,
  p_safe_failure_code text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_resolution private.stripe_payment_resolutions%rowtype;
  v_payment private.stripe_job_payment_intents%rowtype;
  v_account private.stripe_connected_accounts%rowtype;
  v_status text;
begin
  perform private.require_stripe_service_role();
  select * into v_resolution from private.stripe_payment_resolutions where id = p_resolution_id and environment = p_environment for update;
  if v_resolution.id is null then raise exception 'payment_resolution_not_found'; end if;
  if v_resolution.status = 'completed' then return jsonb_build_object('ok', true, 'replayed', true, 'status', v_resolution.status); end if;
  if v_resolution.status not in ('financial_execution_started', 'provider_processing') then raise exception 'resolution_execution_not_claimed'; end if;
  select * into v_payment from private.stripe_job_payment_intents where id = v_resolution.payment_intent_id for update;
  -- Keep historical mapping lookup so a transfer already executed at Stripe
  -- can still be reconciled if guardian authorization was revoked mid-flight.
  select connected.* into v_account
    from private.stripe_guardian_recipient_mappings mapping
    join private.stripe_connected_accounts connected
      on connected.id = mapping.connected_account_id
     and connected.user_id = mapping.guardian_user_id
     and connected.environment = mapping.environment
   where mapping.teen_user_id = v_payment.teen_id
     and mapping.environment = p_environment
   order by mapping.created_at desc
   limit 1;
  if v_resolution.transfer_amount_cents > 0 and p_provider_transfer_id !~ '^tr_[A-Za-z0-9]+$' then raise exception 'provider_transfer_reference_required'; end if;
  if v_resolution.refund_amount_cents > 0 and p_provider_refund_id !~ '^re_[A-Za-z0-9]+$' then raise exception 'provider_refund_reference_required'; end if;
  v_status := case p_provider_status when 'succeeded' then 'completed' when 'processing' then 'provider_processing' else 'failed' end;
  if p_provider_status = 'succeeded' and v_resolution.transfer_amount_cents > 0 then
    if v_account.id is null then raise exception 'guardian_destination_reconciliation_required'; end if;
    insert into private.stripe_job_transfers(
      payment_intent_id, connected_account_id, environment, amount_cents, currency_code,
      provider_transfer_id, provider_source_charge_id, idempotency_key, eligibility_path, status, transferred_at
    ) values (
      v_payment.id, v_account.id, p_environment, v_resolution.transfer_amount_cents, v_resolution.currency_code,
      p_provider_transfer_id, v_payment.provider_charge_id, v_resolution.transfer_idempotency_key,
      v_resolution.eligibility_path, 'paid', now()
    ) on conflict (payment_intent_id) do update set
      provider_transfer_id = coalesce(private.stripe_job_transfers.provider_transfer_id, excluded.provider_transfer_id),
      status = 'paid', transferred_at = coalesce(private.stripe_job_transfers.transferred_at, now()), updated_at = now();
  end if;
  if p_provider_status = 'succeeded' and v_resolution.refund_amount_cents > 0 then
    insert into private.stripe_job_refunds(payment_intent_id, requested_by, environment, amount_cents, provider_refund_id, idempotency_key, reason_code, status)
    values (v_payment.id, v_resolution.financial_operator_id, p_environment, v_resolution.refund_amount_cents, p_provider_refund_id, v_resolution.refund_idempotency_key, 'reviewed_partial_resolution', 'succeeded')
    on conflict (environment, idempotency_key) do update set provider_refund_id = excluded.provider_refund_id, status = 'succeeded', updated_at = now();
  end if;
  update private.stripe_payment_resolutions set
    status = v_status, provider_transfer_id = p_provider_transfer_id,
    provider_refund_id = p_provider_refund_id, safe_failure_code = left(p_safe_failure_code, 120),
    executed_at = case when v_status = 'completed' then now() else executed_at end, updated_at = now()
  where id = v_resolution.id returning * into v_resolution;
  if v_status = 'completed' then
    update private.stripe_job_payment_intents set status = case when v_resolution.refund_amount_cents > 0 then 'partially_refunded' else 'transferred' end, updated_at = now() where id = v_payment.id;
    update public.job_contracts set status = 'completed', closed_at = now() where id = v_resolution.contract_id;
    update public.applications set status = 'completed', updated_at = now() where id = (select application_id from public.job_contracts where id = v_resolution.contract_id);
    update public.jobs set status = 'closed', updated_at = now() where id = (select job_id from public.job_contracts where id = v_resolution.contract_id);
    update public.job_arrival_handshakes set execution_state = 'completed', updated_at = now() where application_id = (select application_id from public.job_contracts where id = v_resolution.contract_id);
    update public.job_payment_obligations set status = 'due', became_due_at = coalesce(became_due_at, now()) where id = v_payment.obligation_id and status in ('pending_release', 'disputed');
    if v_resolution.dispute_id is not null then
      insert into public.payment_dispute_timeline(dispute_id, actor_id, event_type, event_summary)
      values (v_resolution.dispute_id, v_resolution.financial_operator_id, 'provider_resolution_completed', 'The approved server resolution completed through the payment provider.');
    end if;
  end if;
  insert into private.stripe_financial_audit_events(actor_id, environment, event_type, subject_type, subject_id, safe_reason_code, field_names)
  values (v_resolution.financial_operator_id, p_environment, 'resolution_provider_result', 'stripe_payment_resolution', v_resolution.id, v_status, array['status', 'provider_transfer_id', 'provider_refund_id']);
  return jsonb_build_object('ok', true, 'replayed', false, 'resolution_id', v_resolution.id, 'status', v_resolution.status);
end;
$$;

revoke all on function public.stripe_server_create_job_funding_quote_v1(uuid,uuid,uuid)
  from public, anon, authenticated;
grant execute on function public.stripe_server_create_job_funding_quote_v1(uuid,uuid,uuid)
  to service_role;
revoke all on function public.stripe_server_load_resolution_for_execution(uuid,uuid,text,uuid)
  from public, anon, authenticated;
grant execute on function public.stripe_server_load_resolution_for_execution(uuid,uuid,text,uuid)
  to service_role;
revoke all on function public.stripe_server_record_resolution_result(uuid,text,text,text,text,text)
  from public, anon, authenticated;
grant execute on function public.stripe_server_record_resolution_result(uuid,text,text,text,text,text)
  to service_role;
),
  status text not null default 'teen_requested'
    check (status in ('teen_requested','active','revoked','review_required')),
  teen_requested_at timestamptz not null default now(),
  guardian_accepted_at timestamptz,
  guardian_accepted_by uuid references auth.users(id) on delete restrict,
  revoked_at timestamptz,
  revoked_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check ((status = 'active') = (guardian_accepted_at is not null and revoked_at is null)),
  unique (teen_user_id, guardian_user_id, environment, consent_version)
);

create unique index stripe_guardian_payment_auth_active_teen_env
  on private.stripe_guardian_payment_authorizations(teen_user_id, environment)
  where status = 'active';

create table private.stripe_guardian_recipient_mappings (
  id uuid primary key default gen_random_uuid(),
  teen_user_id uuid not null references auth.users(id) on delete restrict,
  guardian_user_id uuid not null references auth.users(id) on delete restrict,
  connected_account_id uuid not null references private.stripe_connected_accounts(id) on delete restrict,
  authorization_id uuid not null references private.stripe_guardian_payment_authorizations(id) on delete restrict,
  environment text not null check (environment in ('test','live')),
  status text not null default 'active' check (status in ('active','revoked','review_required')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  revoked_at timestamptz,
  unique (teen_user_id, environment),
  check ((status = 'revoked') = (revoked_at is not null))
);

create index stripe_guardian_recipient_account_idx
  on private.stripe_guardian_recipient_mappings(connected_account_id, environment, status);
create index stripe_guardian_recipient_owner_idx
  on private.stripe_guardian_recipient_mappings(guardian_user_id, environment, status);

alter table private.stripe_guardian_payment_authorizations enable row level security;
alter table private.stripe_guardian_payment_authorizations force row level security;
alter table private.stripe_guardian_recipient_mappings enable row level security;
alter table private.stripe_guardian_recipient_mappings force row level security;

revoke all on private.stripe_guardian_payment_authorizations from public, anon, authenticated;
revoke all on private.stripe_guardian_recipient_mappings from public, anon, authenticated;
grant select, insert, update, delete on private.stripe_guardian_payment_authorizations to service_role;
grant select, insert, update, delete on private.stripe_guardian_recipient_mappings to service_role;

-- A teen must initiate payment-specific setup. An active Guardian Mode link alone
-- is not sufficient authorization to create a Stripe account or receive transfers.
create or replace function public.stripe_server_record_transfer(
  p_contract_id uuid, p_environment text, p_eligibility_path text,
  p_provider_transfer_id text, p_provider_status text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  control private.stripe_runtime_controls%rowtype;
  contract public.job_contracts%rowtype;
  payment private.stripe_job_payment_intents%rowtype;
  account private.stripe_connected_accounts%rowtype;
  transfer private.stripe_job_transfers%rowtype;
  mapped_status text;
  idempotency text;
begin
  perform private.require_stripe_service_role();
  if p_provider_transfer_id is null or p_provider_transfer_id !~ '^tr_[A-Za-z0-9]+$' then
    raise exception 'provider_transfer_reference_required';
  end if;
  select * into control from private.stripe_runtime_controls where singleton for share;
  if p_environment <> private.stripe_environment_for_mode(control.mode) then
    raise exception 'stripe_environment_mismatch';
  end if;
  if not control.stripe_transfers_enabled or not control.payouts_approved then
    raise exception 'stripe_transfers_disabled';
  end if;
  if p_environment = 'live' and (
    not control.stripe_live_mode_enabled or not control.live_owner_approved
  ) then raise exception 'stripe_live_disabled'; end if;

  select * into contract from public.job_contracts where id = p_contract_id for share;
  if contract.id is null then raise exception 'contract_not_found'; end if;
  select * into payment from private.stripe_job_payment_intents
   where contract_id = contract.id and environment = p_environment
   order by created_at desc limit 1 for update;
  if payment.id is null then raise exception 'payment_intent_not_found'; end if;

  -- Historical mapping is used only to reconcile the exact provider transfer.
  select connected.* into account
    from private.stripe_guardian_recipient_mappings mapping
    join private.stripe_connected_accounts connected
      on connected.id = mapping.connected_account_id
     and connected.user_id = mapping.guardian_user_id
     and connected.environment = mapping.environment
   where mapping.teen_user_id = contract.teen_id
     and mapping.environment = p_environment
   order by mapping.created_at desc
   limit 1;
  if account.id is null then raise exception 'guardian_destination_reconciliation_required'; end if;

  if p_eligibility_path not in ('mutual_completion_confirmed', 'completion_confirmed_after_review', 'completion_without_code_approved', 'partial_completion_approved', 'authorized_safety_exit_payment') then
    raise exception 'invalid_transfer_eligibility_path';
  end if;
  mapped_status := case p_provider_status
    when 'paid' then 'paid'
    when 'failed' then 'failed'
    else 'created'
  end;
  idempotency := p_environment || ':job:' || contract.id::text || ':transfer:1';

  insert into private.stripe_job_transfers(
    payment_intent_id, connected_account_id, environment, amount_cents, currency_code,
    provider_transfer_id, provider_source_charge_id, idempotency_key, eligibility_path,
    status, transferred_at
  ) values (
    payment.id, account.id, p_environment, payment.earnings_amount_cents,
    payment.currency_code, p_provider_transfer_id, payment.provider_charge_id,
    idempotency, p_eligibility_path, mapped_status,
    case when mapped_status in ('created','paid') then now() else null end
  )
  on conflict (payment_intent_id) do update set
    provider_transfer_id = excluded.provider_transfer_id,
    status = excluded.status,
    updated_at = now(),
    transferred_at = coalesce(private.stripe_job_transfers.transferred_at, excluded.transferred_at)
  where private.stripe_job_transfers.provider_transfer_id is null
     or private.stripe_job_transfers.provider_transfer_id = excluded.provider_transfer_id
  returning * into transfer;
  if transfer.id is null then raise exception 'stripe_transfer_reference_conflict'; end if;

  update private.stripe_job_payment_intents
     set status = case when mapped_status = 'failed' then 'transfer_failed' else 'transferred' end,
         updated_at = now()
   where id = payment.id;
  return jsonb_build_object('ok', true, 'transfer_record_id', transfer.id, 'status', transfer.status);
end;
$$;

revoke all on function public.stripe_server_record_transfer(uuid,text,text,text,text)
  from public, anon, authenticated;
grant execute on function public.stripe_server_record_transfer(uuid,text,text,text,text)
  to service_role;
),
  status text not null default 'teen_requested'
    check (status in ('teen_requested','active','revoked','review_required')),
  teen_requested_at timestamptz not null default now(),
  guardian_accepted_at timestamptz,
  guardian_accepted_by uuid references auth.users(id) on delete restrict,
  revoked_at timestamptz,
  revoked_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint stripe_guardian_payment_authorization_active_check
    check (status <> 'active' or (guardian_accepted_at is not null and revoked_at is null)),
  constraint stripe_guardian_payment_authorization_revoked_check
    check (status <> 'revoked' or revoked_at is not null),
  unique (teen_user_id, guardian_user_id, environment, consent_version)
);

create unique index stripe_guardian_payment_auth_active_teen_env
  on private.stripe_guardian_payment_authorizations(teen_user_id, environment)
  where status = 'active';

create table private.stripe_guardian_recipient_mappings (
  id uuid primary key default gen_random_uuid(),
  teen_user_id uuid not null references auth.users(id) on delete restrict,
  guardian_user_id uuid not null references auth.users(id) on delete restrict,
  connected_account_id uuid not null references private.stripe_connected_accounts(id) on delete restrict,
  authorization_id uuid not null references private.stripe_guardian_payment_authorizations(id) on delete restrict,
  environment text not null check (environment in ('test','live')),
  status text not null default 'active' check (status in ('active','revoked','review_required')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  revoked_at timestamptz,
  unique (teen_user_id, environment),
  check ((status = 'revoked') = (revoked_at is not null))
);

create index stripe_guardian_recipient_account_idx
  on private.stripe_guardian_recipient_mappings(connected_account_id, environment, status);
create index stripe_guardian_recipient_owner_idx
  on private.stripe_guardian_recipient_mappings(guardian_user_id, environment, status);

alter table private.stripe_guardian_payment_authorizations enable row level security;
alter table private.stripe_guardian_payment_authorizations force row level security;
alter table private.stripe_guardian_recipient_mappings enable row level security;
alter table private.stripe_guardian_recipient_mappings force row level security;

revoke all on private.stripe_guardian_payment_authorizations from public, anon, authenticated;
revoke all on private.stripe_guardian_recipient_mappings from public, anon, authenticated;
grant select, insert, update, delete on private.stripe_guardian_payment_authorizations to service_role;
grant select, insert, update, delete on private.stripe_guardian_recipient_mappings to service_role;

-- A teen must initiate payment-specific setup. An active Guardian Mode link alone
-- is not sufficient authorization to create a Stripe account or receive transfers.
create or replace function public.request_stripe_guardian_payment_setup(
  p_guardian_link_id uuid,
  p_environment text default 'test'
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  teen public.profiles%rowtype;
  link public.guardian_links%rowtype;
  control private.stripe_runtime_controls%rowtype;
  auth_record private.stripe_guardian_payment_authorizations%rowtype;
  consent_version constant text := 'mort_guardian_connect_v2_2026-12-05';
begin
  if auth.uid() is null then raise exception 'authentication_required' using errcode = '42501'; end if;
  select * into teen from public.profiles where id = auth.uid();
  if teen.id is null or teen.role <> 'teen' or teen.account_status <> 'active' then
    raise exception 'eligible_teen_required' using errcode = '42501';
  end if;
  if teen.date_of_birth is null
     or date_part('year', age(current_date, teen.date_of_birth)) < 13
     or date_part('year', age(current_date, teen.date_of_birth)) >= 18 then
    raise exception 'teen_age_required' using errcode = '42501';
  end if;
  select * into link from public.guardian_links
   where id = p_guardian_link_id and teen_user_id = auth.uid()
     and status = 'active' and teen_consent_at is not null and guardian_consent_at is not null;
  if link.id is null then raise exception 'active_mutual_guardian_link_required' using errcode = '42501'; end if;

  select * into control from private.stripe_runtime_controls where singleton;
  if p_environment <> private.stripe_environment_for_mode(control.mode) then
    raise exception 'stripe_environment_mismatch';
  end if;
  if not control.stripe_connected_onboarding_enabled or not control.connected_accounts_approved then
    raise exception 'stripe_connected_onboarding_disabled';
  end if;
  if p_environment = 'live' and (not control.stripe_live_mode_enabled or not control.live_owner_approved) then
    raise exception 'stripe_live_disabled';
  end if;
  if p_environment = 'test' and (control.mode <> 'sandbox' or not control.sandbox_provider_qa_approved) then
    raise exception 'sandbox_provider_qa_not_approved';
  end if;

  insert into private.stripe_guardian_payment_authorizations(
    teen_user_id, guardian_user_id, guardian_link_id, environment, consent_version,
    consent_text_sha256, status, teen_requested_at, updated_at
  ) values (
    auth.uid(), link.guardian_user_id, link.id, p_environment, consent_version,
    encode(extensions.digest(convert_to(
      'I confirm I am the teen legal guardian and at least 18 years old. I authorize MORT to associate the teen marketplace earnings with a Stripe Express connected account opened in my own legal name. I will provide accurate identity and payout details directly to Stripe and accept the applicable Stripe connected account agreement. I understand Stripe pays out to the bank account attached to my guardian-owned connected account; MORT records the teen marketplace earnings separately, and I am responsible for handling the teen funds in accordance with applicable law. MORT may use this account as the recipient destination for eligible transfers for the teen completed marketplace gigs. This authorization is separate from optional Guardian Mode and may be revoked in MORT, which blocks future transfers but does not reverse transfers already sent.',
      'utf8'
    ), 'sha256'), 'hex'),
    'teen_requested', now(), now()
  )
  on conflict (teen_user_id, guardian_user_id, environment, consent_version)
  do update set status = case
      when private.stripe_guardian_payment_authorizations.status = 'revoked' then 'teen_requested'
      else private.stripe_guardian_payment_authorizations.status end,
    teen_requested_at = case
      when private.stripe_guardian_payment_authorizations.status = 'revoked' then now()
      else private.stripe_guardian_payment_authorizations.teen_requested_at end,
    guardian_accepted_at = case
      when private.stripe_guardian_payment_authorizations.status = 'revoked' then null
      else private.stripe_guardian_payment_authorizations.guardian_accepted_at end,
    guardian_accepted_by = case
      when private.stripe_guardian_payment_authorizations.status = 'revoked' then null
      else private.stripe_guardian_payment_authorizations.guardian_accepted_by end,
    revoked_at = null, revoked_by = null, updated_at = now()
  returning * into auth_record;

  insert into private.stripe_financial_audit_events(
    actor_id, environment, event_type, subject_type, subject_id, field_names
  ) values (
    auth.uid(), p_environment, 'guardian_payment_setup_requested',
    'guardian_payment_authorization', auth_record.id, array['status','teen_requested_at']
  );
  return jsonb_build_object('ok', true, 'authorization_id', auth_record.id,
    'status', auth_record.status, 'consent_version', auth_record.consent_version);
end;
$$;

create or replace function public.accept_stripe_guardian_payment_setup(
  p_authorization_id uuid,
  p_consent_version text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  auth_record private.stripe_guardian_payment_authorizations%rowtype;
  guardian public.profiles%rowtype;
  teen public.profiles%rowtype;
  link public.guardian_links%rowtype;
begin
  if auth.uid() is null then raise exception 'authentication_required' using errcode = '42501'; end if;
  select * into auth_record from private.stripe_guardian_payment_authorizations
   where id = p_authorization_id for update;
  if auth_record.id is null then raise exception 'payment_authorization_not_found'; end if;
  if auth_record.guardian_user_id <> auth.uid() then
    raise exception 'guardian_authorization_actor_required' using errcode = '42501';
  end if;
  if auth_record.consent_version <> p_consent_version then raise exception 'consent_version_mismatch'; end if;
  if auth_record.status <> 'teen_requested' or auth_record.guardian_accepted_at is not null then
    raise exception 'payment_authorization_not_pending';
  end if;

  select * into guardian from public.profiles where id = auth.uid();
  select * into teen from public.profiles where id = auth_record.teen_user_id;
  if guardian.id is null or guardian.role <> 'guardian' or guardian.account_status <> 'active' then
    raise exception 'active_guardian_required' using errcode = '42501';
  end if;
  if guardian.date_of_birth is null or guardian.date_of_birth > (current_date - interval '18 years')::date then
    raise exception 'verified_adult_guardian_required' using errcode = '42501';
  end if;
  if guardian.verification_status <> 'approved'
     or not exists (
       select 1 from public.verification_cases verification
        where verification.user_id = guardian.id
          and verification.verification_type = 'identity'
          and verification.status = 'verified'
          and (verification.expires_at is null or verification.expires_at > now())
     )
     or not exists (
       select 1 from public.verification_cases verification
        where verification.user_id = guardian.id
          and verification.verification_type = 'age'
          and verification.status = 'verified'
          and (verification.expires_at is null or verification.expires_at > now())
     ) then
    raise exception 'verified_guardian_identity_required' using errcode = '42501';
  end if;
  if teen.id is null or teen.role <> 'teen' or teen.account_status <> 'active'
     or teen.date_of_birth is null
     or date_part('year', age(current_date, teen.date_of_birth)) < 13
     or date_part('year', age(current_date, teen.date_of_birth)) >= 18 then
    raise exception 'eligible_teen_required';
  end if;
  select * into link from public.guardian_links
   where id = auth_record.guardian_link_id
     and teen_user_id = auth_record.teen_user_id
     and guardian_user_id = auth.uid()
     and status = 'active'
     and teen_consent_at is not null
     and guardian_consent_at is not null;
  if link.id is null then raise exception 'active_mutual_guardian_link_required'; end if;

  update private.stripe_guardian_payment_authorizations
     set status = 'active', guardian_accepted_at = now(),
         guardian_accepted_by = auth.uid(), updated_at = now()
   where id = auth_record.id
   returning * into auth_record;
  insert into private.stripe_financial_audit_events(
    actor_id, environment, event_type, subject_type, subject_id, field_names
  ) values (
    auth.uid(), auth_record.environment, 'guardian_payment_setup_accepted',
    'guardian_payment_authorization', auth_record.id,
    array['status','guardian_accepted_at','guardian_accepted_by','consent_version','consent_text_sha256']
  );
  return jsonb_build_object('ok', true, 'authorization_id', auth_record.id,
    'status', auth_record.status, 'consent_version', auth_record.consent_version);
end;
$$;

create or replace function public.revoke_stripe_guardian_payment_setup(p_authorization_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare auth_record private.stripe_guardian_payment_authorizations%rowtype;
begin
  if auth.uid() is null then raise exception 'authentication_required' using errcode = '42501'; end if;
  select * into auth_record from private.stripe_guardian_payment_authorizations
   where id = p_authorization_id for update;
  if auth_record.id is null then raise exception 'payment_authorization_not_found'; end if;
  if auth.uid() not in (auth_record.teen_user_id, auth_record.guardian_user_id) then
    raise exception 'payment_authorization_party_required' using errcode = '42501';
  end if;
  update private.stripe_guardian_payment_authorizations
     set status = 'revoked', revoked_at = now(), revoked_by = auth.uid(), updated_at = now()
   where id = auth_record.id;
  update private.stripe_guardian_recipient_mappings
     set status = 'revoked', revoked_at = now(), updated_at = now()
   where authorization_id = auth_record.id and status = 'active';
  insert into private.stripe_financial_audit_events(
    actor_id, environment, event_type, subject_type, subject_id, field_names
  ) values (
    auth.uid(), auth_record.environment, 'guardian_payment_setup_revoked',
    'guardian_payment_authorization', auth_record.id, array['status','revoked_at','revoked_by']
  );
  return jsonb_build_object('ok', true, 'status', 'revoked');
end;
$$;

revoke all on function public.request_stripe_guardian_payment_setup(uuid,text) from public, anon;
revoke all on function public.accept_stripe_guardian_payment_setup(uuid,text) from public, anon;
revoke all on function public.revoke_stripe_guardian_payment_setup(uuid) from public, anon;
grant execute on function public.request_stripe_guardian_payment_setup(uuid,text) to authenticated;
grant execute on function public.accept_stripe_guardian_payment_setup(uuid,text) to authenticated;
grant execute on function public.revoke_stripe_guardian_payment_setup(uuid) to authenticated;

-- Service-only preparation. Stripe account owner is the guardian; the teen ID
-- is only a marketplace beneficiary mapping and never a Stripe legal identity.
create or replace function public.stripe_server_prepare_guardian_connected_account(
  p_guardian_user_id uuid, p_teen_user_id uuid, p_environment text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  guardian public.profiles%rowtype;
  teen public.profiles%rowtype;
  link public.guardian_links%rowtype;
  auth_record private.stripe_guardian_payment_authorizations%rowtype;
  account private.stripe_connected_accounts%rowtype;
  control private.stripe_runtime_controls%rowtype;
begin
  perform private.require_stripe_service_role();
  select * into control from private.stripe_runtime_controls where singleton for share;
  if p_environment is distinct from private.stripe_environment_for_mode(control.mode) then
    raise exception 'stripe_environment_mismatch';
  end if;
  if not control.stripe_connected_onboarding_enabled or not control.connected_accounts_approved then
    raise exception 'stripe_connected_onboarding_disabled';
  end if;
  if p_environment = 'live' and (not control.stripe_live_mode_enabled or not control.live_owner_approved) then
    raise exception 'stripe_live_disabled';
  end if;
  if p_environment = 'test' and (
    control.mode <> 'sandbox' or not control.sandbox_provider_qa_approved
    or control.stripe_live_mode_enabled or control.live_owner_approved
  ) then raise exception 'sandbox_provider_qa_not_approved'; end if;

  select * into guardian from public.profiles where id = p_guardian_user_id;
  select * into teen from public.profiles where id = p_teen_user_id;
  if guardian.id is null or guardian.role <> 'guardian' or guardian.account_status <> 'active' then
    raise exception 'active_guardian_required';
  end if;
  if guardian.date_of_birth is null or guardian.date_of_birth > (current_date - interval '18 years')::date then
    raise exception 'verified_adult_guardian_required';
  end if;
  if guardian.verification_status <> 'approved'
     or not exists (
       select 1 from public.verification_cases verification
        where verification.user_id = guardian.id
          and verification.verification_type = 'identity'
          and verification.status = 'verified'
          and (verification.expires_at is null or verification.expires_at > now())
     )
     or not exists (
       select 1 from public.verification_cases verification
        where verification.user_id = guardian.id
          and verification.verification_type = 'age'
          and verification.status = 'verified'
          and (verification.expires_at is null or verification.expires_at > now())
     ) then raise exception 'verified_guardian_identity_required'; end if;
  if teen.id is null or teen.role <> 'teen' or teen.account_status <> 'active' then
    raise exception 'eligible_teen_required';
  end if;
  if teen.date_of_birth is null
     or date_part('year', age(current_date, teen.date_of_birth)) < 13
     or date_part('year', age(current_date, teen.date_of_birth)) >= 18 then
    raise exception 'teen_age_required';
  end if;
  select * into link from public.guardian_links
   where teen_user_id = p_teen_user_id and guardian_user_id = p_guardian_user_id
     and status = 'active' and teen_consent_at is not null and guardian_consent_at is not null;
  if link.id is null then raise exception 'active_mutual_guardian_link_required'; end if;
  select * into auth_record from private.stripe_guardian_payment_authorizations
   where teen_user_id = p_teen_user_id and guardian_user_id = p_guardian_user_id
     and guardian_link_id = link.id and environment = p_environment
     and status = 'active' and teen_requested_at is not null
     and guardian_accepted_at is not null and revoked_at is null
   order by guardian_accepted_at desc limit 1;
  if auth_record.id is null then raise exception 'payment_specific_guardian_consent_required'; end if;

  if p_environment = 'test' and not exists (
    select 1 from auth.users guardian_auth
    join auth.users teen_auth on teen_auth.id = p_teen_user_id
    where guardian_auth.id = p_guardian_user_id
      and guardian_auth.email_confirmed_at is not null
      and teen_auth.email_confirmed_at is not null
      and lower(split_part(guardian_auth.email, '@', 2)) = 'qa.mortapp.org'
      and lower(split_part(teen_auth.email, '@', 2)) = 'qa.mortapp.org'
  ) then raise exception 'sandbox_test_account_required'; end if;

  -- Do not share one guardian-owned Stripe account across multiple teen
  -- providers until Stripe has explicitly approved that exact arrangement.
  if exists (
    select 1 from private.stripe_guardian_recipient_mappings mapping
     where mapping.guardian_user_id = p_guardian_user_id
       and mapping.environment = p_environment
       and mapping.teen_user_id <> p_teen_user_id
  ) then raise exception 'guardian_multi_teen_account_mapping_not_approved'; end if;

  select * into account from private.stripe_connected_accounts
   where user_id = p_guardian_user_id and environment = p_environment;
  return jsonb_build_object(
    'ok', true, 'existing', account.id is not null,
    'provider_account_id', account.provider_account_id,
    'connected_account_record_id', account.id,
    'guardian_user_id', p_guardian_user_id,
    'teen_user_id', p_teen_user_id,
    'authorization_id', auth_record.id,
    'environment', p_environment
  );
end;
$$;

create or replace function public.stripe_server_record_guardian_connected_account(
  p_guardian_user_id uuid, p_teen_user_id uuid, p_environment text,
  p_provider_account_id text, p_country text default 'US',
  p_default_currency text default 'USD'
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  prepared jsonb;
  account private.stripe_connected_accounts%rowtype;
  auth_record private.stripe_guardian_payment_authorizations%rowtype;
  mapping private.stripe_guardian_recipient_mappings%rowtype;
begin
  perform private.require_stripe_service_role();
  prepared := public.stripe_server_prepare_guardian_connected_account(
    p_guardian_user_id, p_teen_user_id, p_environment
  );
  if p_provider_account_id is null or p_provider_account_id !~ '^acct_[A-Za-z0-9]+$' then
    raise exception 'provider_account_reference_required';
  end if;
  if prepared->>'existing' = 'true'
     and prepared->>'provider_account_id' is distinct from p_provider_account_id then
    raise exception 'guardian_connected_account_reference_conflict';
  end if;

  insert into private.stripe_connected_accounts(
    user_id, environment, provider_account_id, country, default_currency
  ) values (
    p_guardian_user_id, p_environment, p_provider_account_id,
    upper(p_country), upper(p_default_currency)
  )
  on conflict (user_id, environment) do update
    set updated_at = now()
    where private.stripe_connected_accounts.provider_account_id = excluded.provider_account_id
  returning * into account;
  if account.id is null then raise exception 'guardian_connected_account_reference_conflict'; end if;

  select * into auth_record from private.stripe_guardian_payment_authorizations
   where id = (prepared->>'authorization_id')::uuid and status = 'active' for share;
  if auth_record.id is null then raise exception 'payment_specific_guardian_consent_required'; end if;

  insert into private.stripe_guardian_recipient_mappings(
    teen_user_id, guardian_user_id, connected_account_id, authorization_id, environment, status
  ) values (
    p_teen_user_id, p_guardian_user_id, account.id, auth_record.id, p_environment, 'active'
  )
  on conflict (teen_user_id, environment) do update
    set guardian_user_id = excluded.guardian_user_id,
        connected_account_id = excluded.connected_account_id,
        authorization_id = excluded.authorization_id,
        status = 'active', revoked_at = null, updated_at = now()
    where private.stripe_guardian_recipient_mappings.status = 'revoked'
       or (private.stripe_guardian_recipient_mappings.guardian_user_id = excluded.guardian_user_id
           and private.stripe_guardian_recipient_mappings.connected_account_id = excluded.connected_account_id)
  returning * into mapping;
  if mapping.id is null then raise exception 'active_recipient_mapping_conflict'; end if;

  insert into private.stripe_financial_audit_events(
    actor_id, environment, event_type, subject_type, subject_id, field_names
  ) values (
    p_guardian_user_id, p_environment, 'guardian_owned_connected_account_recorded',
    'connected_account', account.id,
    array['guardian_user_id','teen_user_id','provider_account_id','authorization_id']
  );
  return jsonb_build_object('ok', true, 'connected_account_record_id', account.id,
    'recipient_mapping_id', mapping.id, 'guardian_user_id', p_guardian_user_id,
    'teen_user_id', p_teen_user_id);
end;
$$;

create or replace function public.stripe_server_prepare_connected_account(
  p_user_id uuid, p_environment text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform private.require_stripe_service_role();
  raise exception 'guardian_owned_connect_required';
end;
$$;

revoke all on function public.stripe_server_prepare_guardian_connected_account(uuid,uuid,text)
  from public, anon, authenticated;
revoke all on function public.stripe_server_record_guardian_connected_account(uuid,uuid,text,text,text,text)
  from public, anon, authenticated;
revoke all on function public.stripe_server_prepare_connected_account(uuid,text)
  from public, anon, authenticated;
grant execute on function public.stripe_server_prepare_guardian_connected_account(uuid,uuid,text)
  to service_role;
grant execute on function public.stripe_server_record_guardian_connected_account(uuid,uuid,text,text,text,text)
  to service_role;
grant execute on function public.stripe_server_prepare_connected_account(uuid,text)
  to service_role;

-- A transfer can only resolve to a guardian-owned account through the current
-- payment-specific consent mapping and a still-active mutually-consented link.
create or replace function private.stripe_connected_account_for_teen(
  p_teen_user_id uuid, p_environment text
)
returns private.stripe_connected_accounts
language plpgsql
stable
security definer
set search_path = ''
as $$
declare account private.stripe_connected_accounts%rowtype;
begin
  perform private.require_stripe_service_role();
  select connected.* into account
    from private.stripe_guardian_recipient_mappings mapping
    join private.stripe_connected_accounts connected
      on connected.id = mapping.connected_account_id
     and connected.user_id = mapping.guardian_user_id
     and connected.environment = mapping.environment
    join private.stripe_guardian_payment_authorizations authorization
      on authorization.id = mapping.authorization_id
     and authorization.teen_user_id = mapping.teen_user_id
     and authorization.guardian_user_id = mapping.guardian_user_id
     and authorization.environment = mapping.environment
     and authorization.status = 'active'
     and authorization.guardian_accepted_at is not null
     and authorization.revoked_at is null
    join public.guardian_links link
      on link.id = authorization.guardian_link_id
     and link.teen_user_id = mapping.teen_user_id
     and link.guardian_user_id = mapping.guardian_user_id
     and link.status = 'active'
     and link.teen_consent_at is not null
     and link.guardian_consent_at is not null
    join public.profiles guardian
      on guardian.id = mapping.guardian_user_id
     and guardian.role = 'guardian'
     and guardian.account_status = 'active'
     and guardian.verification_status = 'approved'
     and guardian.date_of_birth <= (current_date - interval '18 years')::date
    join public.profiles teen
      on teen.id = mapping.teen_user_id
     and teen.role = 'teen'
     and teen.account_status = 'active'
     and teen.date_of_birth > (current_date - interval '18 years')::date
     and teen.date_of_birth <= (current_date - interval '13 years')::date
   where mapping.teen_user_id = p_teen_user_id
     and mapping.environment = p_environment
     and mapping.status = 'active'
     and mapping.revoked_at is null
     and exists (
       select 1 from public.verification_cases verification
        where verification.user_id = guardian.id
          and verification.verification_type = 'identity'
          and verification.status = 'verified'
          and (verification.expires_at is null or verification.expires_at > now())
     )
     and exists (
       select 1 from public.verification_cases verification
        where verification.user_id = guardian.id
          and verification.verification_type = 'age'
          and verification.status = 'verified'
          and (verification.expires_at is null or verification.expires_at > now())
     )
   limit 1;
  return account;
end;
$$;
revoke all on function private.stripe_connected_account_for_teen(uuid,text) from public, anon, authenticated;
grant execute on function private.stripe_connected_account_for_teen(uuid,text) to service_role;

-- Settlement and tip transfer preparation now resolve the teen's approved
-- recipient mapping instead of looking for a teen-owned Stripe account.
create or replace function public.stripe_server_prepare_settlement_transfer_v1(
  p_payment_intent_id uuid, p_environment text, p_eligibility_path text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  payment private.stripe_job_payment_intents%rowtype;
  settlement private.stripe_job_settlements%rowtype;
  account private.stripe_connected_accounts%rowtype;
  transfer private.stripe_job_transfers%rowtype;
begin
  perform private.require_stripe_service_role();
  select * into payment from private.stripe_job_payment_intents
   where id = p_payment_intent_id and environment = p_environment for share;
  if payment.id is null then raise exception 'payment_intent_not_found'; end if;
  if payment.normalized_state <> 'SUCCEEDED' then raise exception 'provider_confirmed_funding_required'; end if;
  select * into settlement from private.stripe_job_settlements where payment_intent_id = payment.id;
  if settlement.id is null then raise exception 'finalized_settlement_required'; end if;
  if settlement.compensated_base_cents <= 0 then raise exception 'positive_compensation_required'; end if;

  account := private.stripe_connected_account_for_teen(payment.teen_id, p_environment);
  if account.id is null or account.onboarding_status <> 'complete'
     or not account.details_submitted or not account.payouts_enabled
     or account.transfers_capability_status <> 'active'
     or account.requirements_status <> 'satisfied'
  then raise exception 'connected_account_not_ready'; end if;

  select * into transfer from private.stripe_job_transfers
   where payment_intent_id = payment.id for update;
  if transfer.id is not null then
    return jsonb_build_object('ok', true, 'existing', true,
      'transfer_record_id', transfer.id, 'provider_transfer_id', transfer.provider_transfer_id,
      'status', transfer.status, 'amount_cents', transfer.amount_cents,
      'currency_code', transfer.currency_code,
      'provider_connected_account_id', account.provider_account_id,
      'provider_source_charge_id', transfer.provider_source_charge_id,
      'transfer_group', payment.transfer_group, 'idempotency_key', transfer.idempotency_key);
  end if;

  insert into private.stripe_job_transfers(
    payment_intent_id, connected_account_id, environment, amount_cents,
    currency_code, provider_source_charge_id, idempotency_key, eligibility_path, status
  ) values (
    payment.id, account.id, p_environment, settlement.compensated_base_cents,
    payment.currency_code, payment.provider_charge_id,
    p_environment || ':settlement-transfer:' || settlement.id::text,
    p_eligibility_path, 'pending'
  ) returning * into transfer;

  return jsonb_build_object('ok', true, 'existing', false,
    'transfer_record_id', transfer.id, 'amount_cents', transfer.amount_cents,
    'currency_code', transfer.currency_code,
    'provider_connected_account_id', account.provider_account_id,
    'provider_source_charge_id', transfer.provider_source_charge_id,
    'transfer_group', payment.transfer_group, 'idempotency_key', transfer.idempotency_key);
end;
$$;

create or replace function public.stripe_server_prepare_tip_transfer_v1(
  p_tip_attempt_id uuid, p_environment text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  tip private.stripe_tip_attempts%rowtype;
  account private.stripe_connected_accounts%rowtype;
  transfer private.stripe_tip_transfers%rowtype;
begin
  perform private.require_stripe_service_role();
  select * into tip from private.stripe_tip_attempts
   where id = p_tip_attempt_id and environment = p_environment for share;
  if tip.id is null then raise exception 'tip_attempt_not_found'; end if;
  if tip.normalized_state <> 'SUCCEEDED' then raise exception 'tip_provider_confirmation_required'; end if;
  account := private.stripe_connected_account_for_teen(tip.worker_id, p_environment);
  if account.id is null or account.onboarding_status <> 'complete'
     or not account.payouts_enabled or account.transfers_capability_status <> 'active'
     or account.requirements_status <> 'satisfied'
  then raise exception 'connected_account_not_ready'; end if;
  select * into transfer from private.stripe_tip_transfers
   where tip_attempt_id = tip.id for update;
  if transfer.id is not null then
    return jsonb_build_object('ok', true, 'existing', true,
      'tip_transfer_id', transfer.id, 'provider_transfer_id', transfer.provider_transfer_id,
      'status', transfer.status);
  end if;
  insert into private.stripe_tip_transfers(
    tip_attempt_id, connected_account_id, environment, amount_cents,
    currency_code, idempotency_key
  ) values (
    tip.id, account.id, p_environment, tip.teen_amount_cents, tip.currency_code,
    p_environment || ':tip-transfer:' || tip.id::text
  ) returning * into transfer;
  return jsonb_build_object('ok', true, 'existing', false,
    'tip_transfer_id', transfer.id, 'amount_cents', transfer.amount_cents,
    'currency_code', transfer.currency_code,
    'provider_connected_account_id', account.provider_account_id,
    'provider_source_charge_id', null, 'idempotency_key', transfer.idempotency_key);
end;
$$;

revoke all on function public.stripe_server_prepare_settlement_transfer_v1(uuid,text,text)
  from public, anon, authenticated;
revoke all on function public.stripe_server_prepare_tip_transfer_v1(uuid,text)
  from public, anon, authenticated;
grant execute on function public.stripe_server_prepare_settlement_transfer_v1(uuid,text,text)
  to service_role;
grant execute on function public.stripe_server_prepare_tip_transfer_v1(uuid,text)
  to service_role;

create or replace function public.stripe_server_prepare_transfer(
  p_contract_id uuid, p_environment text, p_eligibility_path text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  control private.stripe_runtime_controls%rowtype;
  contract public.job_contracts%rowtype;
  payment private.stripe_job_payment_intents%rowtype;
  account private.stripe_connected_accounts%rowtype;
  existing private.stripe_job_transfers%rowtype;
  active_dispute boolean;
  active_nonpayment_dispute boolean;
  idem text;
begin
  perform private.require_stripe_service_role();
  select * into control from private.stripe_runtime_controls where singleton for share;
  if p_environment <> private.stripe_environment_for_mode(control.mode) then raise exception 'stripe_environment_mismatch'; end if;
  if not control.stripe_transfers_enabled or not control.payouts_approved then raise exception 'stripe_transfers_disabled'; end if;
  if p_environment = 'live' and (not control.stripe_live_mode_enabled or not control.live_owner_approved) then raise exception 'stripe_live_disabled'; end if;
  if p_eligibility_path not in ('mutual_completion_confirmed', 'completion_confirmed_after_review', 'completion_without_code_approved', 'partial_completion_approved', 'authorized_safety_exit_payment') then raise exception 'invalid_transfer_eligibility_path'; end if;
  select * into contract from public.job_contracts where id = p_contract_id for share;
  if contract.id is null or contract.status <> 'completed' then raise exception 'completed_contract_required'; end if;
  select * into payment from private.stripe_job_payment_intents
    where contract_id = contract.id and environment = p_environment order by created_at desc limit 1 for update;
  if payment.id is null or payment.status <> 'funded' or payment.provider_charge_id is null then raise exception 'funded_payment_required'; end if;

  account := private.stripe_connected_account_for_teen(contract.teen_id, p_environment);
  if account.id is null or not account.payouts_enabled
     or account.transfers_capability_status <> 'active'
     or account.onboarding_status <> 'complete'
     or account.requirements_status <> 'satisfied'
  then raise exception 'eligible_guardian_connected_account_required'; end if;

  select exists(select 1 from private.stripe_job_disputes dispute
    where dispute.payment_intent_id = payment.id and dispute.status not in ('won', 'closed'))
    into active_dispute;
  select exists(select 1 from public.payment_disputes dispute
    where dispute.contract_id = contract.id and dispute.status not in ('resolved', 'closed', 'dismissed'))
    into active_nonpayment_dispute;
  if active_dispute or active_nonpayment_dispute then raise exception 'active_dispute_blocks_transfer'; end if;
  if exists(select 1 from private.stripe_job_refunds refund
    where refund.payment_intent_id = payment.id and refund.status = 'succeeded')
  then raise exception 'refund_blocks_transfer'; end if;

  select * into existing from private.stripe_job_transfers where payment_intent_id = payment.id;
  idem := p_environment || ':job:' || contract.id::text || ':transfer:1';
  return jsonb_build_object(
    'ok', true, 'existing', existing.id is not null, 'transfer_record_id', existing.id,
    'provider_transfer_id', existing.provider_transfer_id,
    'payment_record_id', payment.id, 'provider_source_charge_id', payment.provider_charge_id,
    'provider_connected_account_id', account.provider_account_id,
    'guardian_user_id', account.user_id, 'teen_user_id', contract.teen_id,
    'amount_cents', payment.earnings_amount_cents, 'currency_code', payment.currency_code,
    'transfer_group', payment.transfer_group, 'idempotency_key', idem,
    'eligibility_path', p_eligibility_path
  );
end;
$$;

revoke all on function public.stripe_server_prepare_transfer(uuid,text,text)
  from public, anon, authenticated;
grant execute on function public.stripe_server_prepare_transfer(uuid,text,text)
  to service_role;

-- Teen-facing status is deliberately read-only and omits guardian KYC/bank data.
create or replace function public.get_my_stripe_recipient_status()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  teen_id uuid := auth.uid();
  v_environment text;
  authorization private.stripe_guardian_payment_authorizations%rowtype;
  mapping private.stripe_guardian_recipient_mappings%rowtype;
  account private.stripe_connected_accounts%rowtype;
begin
  if teen_id is null then raise exception 'authentication_required' using errcode = '42501'; end if;
  if not exists (select 1 from public.profiles where id = teen_id and role = 'teen') then
    raise exception 'teen_account_required' using errcode = '42501';
  end if;
  select private.stripe_environment_for_mode(mode) into v_environment
    from private.stripe_runtime_controls where singleton;
  select * into authorization from private.stripe_guardian_payment_authorizations
   where teen_user_id = teen_id and private.stripe_guardian_payment_authorizations.environment = v_environment
   order by created_at desc limit 1;
  select * into mapping from private.stripe_guardian_recipient_mappings
   where teen_user_id = teen_id and private.stripe_guardian_recipient_mappings.environment = v_environment and status = 'active'
     and revoked_at is null;
  if mapping.id is not null then
    select * into account from private.stripe_connected_accounts
     where id = mapping.connected_account_id and user_id = mapping.guardian_user_id
       and environment = mapping.environment;
  end if;
  return jsonb_build_object(
    'status', case
      when mapping.id is not null and account.id is not null and not exists (
        select 1 from public.profiles guardian
         where guardian.id = mapping.guardian_user_id
           and guardian.role = 'guardian' and guardian.account_status = 'active'
           and guardian.verification_status = 'approved'
           and guardian.date_of_birth <= (current_date - interval '18 years')::date
           and exists (
             select 1 from public.verification_cases verification
              where verification.user_id = guardian.id
                and verification.verification_type = 'identity'
                and verification.status = 'verified'
                and (verification.expires_at is null or verification.expires_at > now())
           )
           and exists (
             select 1 from public.verification_cases verification
              where verification.user_id = guardian.id
                and verification.verification_type = 'age'
                and verification.status = 'verified'
                and (verification.expires_at is null or verification.expires_at > now())
           )
      ) then 'review_required'
      when mapping.id is not null and account.id is not null then account.onboarding_status
      when authorization.status = 'teen_requested' then 'guardian_consent_pending'
      when authorization.status = 'revoked' then 'revoked'
      when authorization.status = 'review_required' then 'review_required'
      else 'not_started' end,
    'payment_authorization_status', authorization.status,
    'guardian_consent_pending', authorization.status = 'teen_requested',
    'recipient_ready', coalesce(
      account.onboarding_status = 'complete'
      and account.details_submitted
      and account.payouts_enabled
      and account.transfers_capability_status = 'active'
      and account.requirements_status = 'satisfied'
      and exists (
        select 1 from public.profiles guardian
         where guardian.id = mapping.guardian_user_id
           and guardian.role = 'guardian' and guardian.account_status = 'active'
           and guardian.verification_status = 'approved'
           and guardian.date_of_birth <= (current_date - interval '18 years')::date
           and exists (
             select 1 from public.verification_cases verification
              where verification.user_id = guardian.id
                and verification.verification_type = 'identity'
                and verification.status = 'verified'
                and (verification.expires_at is null or verification.expires_at > now())
           )
           and exists (
             select 1 from public.verification_cases verification
              where verification.user_id = guardian.id
                and verification.verification_type = 'age'
                and verification.status = 'verified'
                and (verification.expires_at is null or verification.expires_at > now())
           )
      )
      and exists (
        select 1 from public.profiles teen
         where teen.id = mapping.teen_user_id
           and teen.role = 'teen' and teen.account_status = 'active'
           and teen.date_of_birth > (current_date - interval '18 years')::date
           and teen.date_of_birth <= (current_date - interval '13 years')::date
      ), false
    ),
    'provider', 'stripe'
  );
end;
$$;

create or replace function public.get_my_pending_stripe_guardian_payment_setups()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare guardian_id uuid := auth.uid(); result jsonb;
begin
  if guardian_id is null then raise exception 'authentication_required' using errcode = '42501'; end if;
  if not exists (
    select 1 from public.profiles
     where id = guardian_id and role = 'guardian' and account_status = 'active'
       and verification_status = 'approved'
       and date_of_birth is not null
       and date_of_birth <= (current_date - interval '18 years')::date
  ) or not exists (
    select 1 from public.verification_cases verification
     where verification.user_id = guardian_id
       and verification.verification_type = 'identity'
       and verification.status = 'verified'
       and (verification.expires_at is null or verification.expires_at > now())
  ) or not exists (
    select 1 from public.verification_cases verification
     where verification.user_id = guardian_id
       and verification.verification_type = 'age'
       and verification.status = 'verified'
       and (verification.expires_at is null or verification.expires_at > now())
  ) then raise exception 'verified_adult_guardian_required' using errcode = '42501'; end if;

  select coalesce(jsonb_agg(jsonb_build_object(
    'authorization_id', authorization.id,
    'teen_user_id', teen.id,
    'teen_display_name', coalesce(nullif(btrim(teen.display_name), ''), 'MORT teen'),
    'consent_version', authorization.consent_version,
    'needs_consent', authorization.status = 'teen_requested',
    'requested_at', authorization.teen_requested_at
  ) order by authorization.teen_requested_at), '[]'::jsonb)
  into result
  from private.stripe_guardian_payment_authorizations authorization
  join public.profiles teen on teen.id = authorization.teen_user_id
  join public.guardian_links link
    on link.id = authorization.guardian_link_id
   and link.teen_user_id = authorization.teen_user_id
   and link.guardian_user_id = guardian_id
   and link.status = 'active'
   and link.teen_consent_at is not null
   and link.guardian_consent_at is not null
  where authorization.guardian_user_id = guardian_id
    and authorization.status in ('teen_requested','active')
    and authorization.revoked_at is null
    and (
      authorization.status = 'teen_requested'
      or not exists (
        select 1
          from private.stripe_guardian_recipient_mappings mapping
          join private.stripe_connected_accounts connected
            on connected.id = mapping.connected_account_id
           and connected.user_id = guardian_id
           and connected.environment = mapping.environment
         where mapping.authorization_id = authorization.id
           and mapping.status = 'active'
           and mapping.revoked_at is null
           and connected.onboarding_status = 'complete'
           and connected.details_submitted
           and connected.payouts_enabled
           and connected.transfers_capability_status = 'active'
           and connected.requirements_status = 'satisfied'
      )
    )
    and authorization.environment = (
      select private.stripe_environment_for_mode(mode)
      from private.stripe_runtime_controls where singleton
    );
  return jsonb_build_object('ok', true, 'pending', result);
end;
$$;

revoke all on function public.get_my_stripe_recipient_status() from public, anon;
revoke all on function public.get_my_pending_stripe_guardian_payment_setups() from public, anon;
grant execute on function public.get_my_stripe_recipient_status() to authenticated;
grant execute on function public.get_my_pending_stripe_guardian_payment_setups() to authenticated;

create or replace function public.get_my_stripe_guardian_payment_setup_options()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare result jsonb;
begin
  if auth.uid() is null then raise exception 'authentication_required' using errcode = '42501'; end if;
  if not exists (select 1 from public.profiles where id = auth.uid() and role = 'teen' and account_status = 'active') then
    raise exception 'teen_account_required' using errcode = '42501';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object(
    'guardian_link_id', link.id,
    'guardian_user_id', link.guardian_user_id,
    'guardian_display_name', coalesce(nullif(btrim(guardian.display_name), ''), 'Guardian')
  ) order by link.created_at), '[]'::jsonb)
  into result
  from public.guardian_links link
  join public.profiles guardian on guardian.id = link.guardian_user_id
  where link.teen_user_id = auth.uid()
    and link.status = 'active'
    and link.teen_consent_at is not null
    and link.guardian_consent_at is not null
    and guardian.role = 'guardian'
    and guardian.account_status = 'active';
  return jsonb_build_object('ok', true, 'guardians', result);
end;
$$;
revoke all on function public.get_my_stripe_guardian_payment_setup_options() from public, anon;
grant execute on function public.get_my_stripe_guardian_payment_setup_options() to authenticated;


-- Funding quotes must evaluate the currently authorized guardian-owned account.
create or replace function public.stripe_server_create_job_funding_quote_v1(
  p_payer_id uuid,
  p_contract_id uuid,
  p_request_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_now timestamptz := clock_timestamp();
  v_control private.stripe_runtime_controls%rowtype;
  v_environment text;
  v_contract public.job_contracts%rowtype;
  v_job public.jobs%rowtype;
  v_obligation public.job_payment_obligations%rowtype;
  v_payer public.profiles%rowtype;
  v_worker public.profiles%rowtype;
  v_fee_policy private.stripe_financial_policy_versions%rowtype;
  v_fair record;
  v_account private.stripe_connected_accounts%rowtype;
  v_readiness text;
  v_fee integer;
  v_request_hash text;
  v_existing private.stripe_job_funding_quotes%rowtype;
  v_quote private.stripe_job_funding_quotes%rowtype;
  v_quote_id uuid := gen_random_uuid();
  v_superseded_id uuid;
begin
  perform private.require_stripe_service_role();
  if p_payer_id is null or p_contract_id is null or p_request_id is null then
    raise exception 'funding_quote_identifiers_required';
  end if;
  select * into v_control from private.stripe_runtime_controls where singleton for share;
  v_environment := private.stripe_environment_for_mode(v_control.mode);
  if v_environment is null then raise exception 'stripe_mode_disabled'; end if;
  if not v_control.stripe_payments_enabled or not v_control.stripe_job_funding_enabled then
    raise exception 'stripe_job_funding_disabled';
  end if;
  if v_environment = 'live' and (
    not v_control.stripe_live_mode_enabled or not v_control.live_owner_approved
  ) then
    raise exception 'stripe_live_disabled';
  end if;

  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
    v_environment || ':' || p_payer_id::text || ':' || p_contract_id::text, 0
  ));
  v_request_hash := encode(extensions.digest(
    convert_to(jsonb_build_object('contract_id', p_contract_id)::text, 'utf8'), 'sha256'
  ), 'hex');
  select * into v_existing
  from private.stripe_job_funding_quotes
  where environment = v_environment and payer_id = p_payer_id and request_id = p_request_id;
  if v_existing.id is not null then
    if v_existing.request_payload_sha256 <> v_request_hash then
      raise exception 'funding_quote_request_conflict';
    end if;
    return private.job_funding_quote_dto_v1(v_existing) || jsonb_build_object('idempotent', true);
  end if;

  select * into v_contract from public.job_contracts where id = p_contract_id for share;
  if v_contract.id is null or v_contract.adult_id is null or v_contract.adult_id <> p_payer_id then
    raise exception 'adult_contract_party_required' using errcode = '42501';
  end if;
  if v_contract.status <> 'active' or v_contract.active_version_id is null then
    raise exception 'active_contract_required';
  end if;
  select * into v_job from public.jobs where id = v_contract.job_id for share;
  if v_job.id is null or v_job.poster_id <> p_payer_id then
    raise exception 'fundable_job_required';
  end if;
  select * into v_payer from public.profiles where id = v_contract.adult_id;
  select * into v_worker from public.profiles where id = v_contract.teen_id;
  if v_payer.id is null or v_worker.id is null
     or v_payer.role <> 'adult' or v_worker.role <> 'teen'
     or v_payer.account_status <> 'active' or v_worker.account_status <> 'active' then
    raise exception 'eligible_contract_parties_required';
  end if;
  if v_environment = 'test' and (not v_payer.is_test_account or not v_worker.is_test_account) then
    raise exception 'sandbox_test_contract_required';
  end if;
  select * into v_obligation
  from public.job_payment_obligations
  where contract_id = v_contract.id
    and contract_version_id = v_contract.active_version_id
  for share;
  if v_obligation.id is null or v_obligation.amount_cents <= 0
     or v_obligation.obligated_poster_id <> p_payer_id
     or v_obligation.worker_id <> v_contract.teen_id then
    raise exception 'fundable_obligation_required';
  end if;
  if v_obligation.currency_code <> v_control.currency_code then
    raise exception 'funding_quote_currency_mismatch';
  end if;

  select * into v_fee_policy
  from private.resolve_financial_policy_v1(
    v_environment, 'service_fee', v_obligation.currency_code, 'global', v_now
  );
  if v_fee_policy.id is null then raise exception 'service_fee_policy_missing'; end if;
  select * into v_fair
  from private.evaluate_fair_pay_v1(
    v_obligation.amount_cents, v_environment, v_obligation.currency_code,
    v_job.category, v_now
  );
  if not v_fair.may_continue then raise exception 'fair_pay_rejected'; end if;

  v_fee := private.calculate_mort_service_fee_v1(v_obligation.amount_cents, v_fee_policy.id);
  if v_obligation.amount_cents + v_fee > 100000000 then
    raise exception 'payment_amount_limit_exceeded';
  end if;

  v_account := private.stripe_connected_account_for_teen(v_contract.teen_id, v_environment);
  v_readiness := case
    when v_account.id is null then 'NOT_STARTED'
    when v_account.onboarding_status in ('restricted', 'disconnected')
      or v_account.requirements_status = 'restricted' then 'RESTRICTED'
    when v_account.onboarding_status = 'action_required'
      or v_account.requirements_status in ('currently_due', 'past_due') then 'ACTION_REQUIRED'
    when v_account.onboarding_status = 'complete'
      and v_account.details_submitted and v_account.payouts_enabled
      and v_account.transfers_capability_status = 'active'
      and v_account.requirements_status = 'satisfied'
      and v_account.guardian_requirement_status = 'provider_managed_satisfied'
      then 'READY_FOR_TRANSFER'
    else 'PENDING'
  end;

  update private.stripe_job_funding_quotes
  set state = 'EXPIRED', expired_at = v_now
  where environment = v_environment
    and payer_id = p_payer_id
    and contract_version_id = v_contract.active_version_id
    and state = 'ACTIVE'
    and expires_at <= v_now;

  update private.stripe_job_funding_quotes
  set state = 'SUPERSEDED', superseded_at = v_now
  where environment = v_environment
    and payer_id = p_payer_id
    and contract_version_id = v_contract.active_version_id
    and state = 'ACTIVE'
  returning id into v_superseded_id;

  insert into private.stripe_job_funding_quotes (
    id, environment, payer_id, worker_id, job_id, contract_id,
    contract_version_id, obligation_id, base_pay_cents, service_fee_cents,
    authoritative_total_cents, currency_code, financial_policy_version_id,
    fair_pay_policy_version_id, fair_pay_decision, connected_account_id,
    connected_account_readiness, payment_eligibility, provider_availability,
    request_id, request_payload_sha256, state, created_at, expires_at
  ) values (
    v_quote_id, v_environment, p_payer_id, v_contract.teen_id, v_contract.job_id,
    v_contract.id, v_contract.active_version_id, v_obligation.id,
    v_obligation.amount_cents, v_fee, v_obligation.amount_cents + v_fee,
    v_obligation.currency_code, v_fee_policy.id, v_fair.policy_version_id,
    v_fair.decision, v_account.id, v_readiness,
    v_readiness = 'READY_FOR_TRANSFER', 'NOT_CHECKED', p_request_id,
    v_request_hash, 'ACTIVE', v_now,
    v_now + pg_catalog.make_interval(secs => v_fee_policy.quote_ttl_seconds)
  ) returning * into v_quote;

  if v_superseded_id is not null then
    update private.stripe_job_funding_quotes
    set superseded_by_quote_id = v_quote.id
    where id = v_superseded_id;
  end if;
  return private.job_funding_quote_dto_v1(v_quote) || jsonb_build_object('idempotent', false);
end;
$$;

-- Financial operations require an active teen-to-guardian mapping before an
-- execution claim is issued.
create or replace function public.stripe_server_load_resolution_for_execution(
  p_actor_id uuid,
  p_resolution_id uuid,
  p_environment text,
  p_request_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_control private.stripe_runtime_controls%rowtype;
  v_resolution private.stripe_payment_resolutions%rowtype;
  v_payment private.stripe_job_payment_intents%rowtype;
  v_account private.stripe_connected_accounts%rowtype;
begin
  perform private.require_stripe_service_role();
  if not private.has_stripe_financial_role(p_actor_id, array['payment_operations']) then raise exception 'payment_operations_role_required'; end if;
  select * into v_control from private.stripe_runtime_controls where singleton for share;
  if p_environment <> private.stripe_environment_for_mode(v_control.mode) or p_environment <> 'test' then raise exception 'stripe_live_disabled'; end if;
  if not v_control.stripe_transfers_enabled or not v_control.payouts_approved then raise exception 'stripe_transfers_disabled'; end if;
  select * into v_resolution from private.stripe_payment_resolutions where id = p_resolution_id and environment = p_environment for update;
  if v_resolution.id is null then raise exception 'payment_resolution_not_found'; end if;
  if v_resolution.reviewer_id = p_actor_id then raise exception 'reviewer_financial_operator_separation_required'; end if;
  if v_resolution.status = 'completed' then
    return jsonb_build_object('ok', true, 'replayed', true, 'resolution_id', v_resolution.id, 'status', v_resolution.status);
  end if;
  if v_resolution.status not in ('reviewed_pending_financial_execution', 'financial_execution_started', 'provider_processing') then raise exception 'payment_resolution_not_executable'; end if;
  if v_resolution.execution_request_id is not null and v_resolution.execution_request_id <> p_request_id then raise exception 'resolution_execution_already_claimed'; end if;
  if v_resolution.refund_amount_cents > 0 and not v_control.stripe_refunds_enabled then raise exception 'stripe_refunds_disabled'; end if;
  if v_resolution.dispute_id is not null and exists (
    select 1 from public.payment_disputes dispute where dispute.id = v_resolution.dispute_id and dispute.status not in ('resolved_payment_recommended', 'resolved_partial_payment_recommended')
  ) then raise exception 'resolution_changed_or_reopened'; end if;
  select * into v_payment from private.stripe_job_payment_intents where id = v_resolution.payment_intent_id for update;
  if v_payment.status not in ('funded', 'disputed', 'transfer_pending') then raise exception 'payment_state_blocks_resolution'; end if;
  v_account := private.stripe_connected_account_for_teen(v_payment.teen_id, p_environment);
  if v_account.id is not null and (
    v_account.onboarding_status <> 'complete' or not v_account.payouts_enabled
    or v_account.transfers_capability_status <> 'active'
    or v_account.requirements_status <> 'satisfied'
  ) then v_account := null; end if;
  if v_account.id is null then raise exception 'eligible_connected_account_required'; end if;
  update private.stripe_payment_resolutions set
    status = 'financial_execution_started', financial_operator_id = p_actor_id,
    execution_request_id = p_request_id, updated_at = now()
  where id = v_resolution.id returning * into v_resolution;
  insert into private.stripe_financial_audit_events(actor_id, environment, event_type, subject_type, subject_id, safe_reason_code, field_names)
  values (p_actor_id, p_environment, 'resolution_execution_claimed', 'stripe_payment_resolution', v_resolution.id, 'server_resolution_loaded', array['financial_operator_id', 'execution_request_id']);
  return jsonb_build_object(
    'ok', true, 'replayed', false, 'resolution_id', v_resolution.id,
    'transfer_amount_cents', v_resolution.transfer_amount_cents,
    'refund_amount_cents', v_resolution.refund_amount_cents,
    'currency_code', v_resolution.currency_code,
    'provider_connected_account_id', v_account.provider_account_id,
    'provider_source_charge_id', v_payment.provider_charge_id,
    'provider_payment_intent_id', v_payment.provider_payment_intent_id,
    'transfer_idempotency_key', v_resolution.transfer_idempotency_key,
    'refund_idempotency_key', v_resolution.refund_idempotency_key
  );
end;
$$;

-- Provider results must remain reconcilable against the historical destination
-- even if a guardian revokes authorization after a transfer has already started.
create or replace function public.stripe_server_record_resolution_result(
  p_resolution_id uuid,
  p_environment text,
  p_provider_transfer_id text,
  p_provider_refund_id text,
  p_provider_status text,
  p_safe_failure_code text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_resolution private.stripe_payment_resolutions%rowtype;
  v_payment private.stripe_job_payment_intents%rowtype;
  v_account private.stripe_connected_accounts%rowtype;
  v_status text;
begin
  perform private.require_stripe_service_role();
  select * into v_resolution from private.stripe_payment_resolutions where id = p_resolution_id and environment = p_environment for update;
  if v_resolution.id is null then raise exception 'payment_resolution_not_found'; end if;
  if v_resolution.status = 'completed' then return jsonb_build_object('ok', true, 'replayed', true, 'status', v_resolution.status); end if;
  if v_resolution.status not in ('financial_execution_started', 'provider_processing') then raise exception 'resolution_execution_not_claimed'; end if;
  select * into v_payment from private.stripe_job_payment_intents where id = v_resolution.payment_intent_id for update;
  -- Keep historical mapping lookup so a transfer already executed at Stripe
  -- can still be reconciled if guardian authorization was revoked mid-flight.
  select connected.* into v_account
    from private.stripe_guardian_recipient_mappings mapping
    join private.stripe_connected_accounts connected
      on connected.id = mapping.connected_account_id
     and connected.user_id = mapping.guardian_user_id
     and connected.environment = mapping.environment
   where mapping.teen_user_id = v_payment.teen_id
     and mapping.environment = p_environment
   order by mapping.created_at desc
   limit 1;
  if v_resolution.transfer_amount_cents > 0 and p_provider_transfer_id !~ '^tr_[A-Za-z0-9]+$' then raise exception 'provider_transfer_reference_required'; end if;
  if v_resolution.refund_amount_cents > 0 and p_provider_refund_id !~ '^re_[A-Za-z0-9]+$' then raise exception 'provider_refund_reference_required'; end if;
  v_status := case p_provider_status when 'succeeded' then 'completed' when 'processing' then 'provider_processing' else 'failed' end;
  if p_provider_status = 'succeeded' and v_resolution.transfer_amount_cents > 0 then
    if v_account.id is null then raise exception 'guardian_destination_reconciliation_required'; end if;
    insert into private.stripe_job_transfers(
      payment_intent_id, connected_account_id, environment, amount_cents, currency_code,
      provider_transfer_id, provider_source_charge_id, idempotency_key, eligibility_path, status, transferred_at
    ) values (
      v_payment.id, v_account.id, p_environment, v_resolution.transfer_amount_cents, v_resolution.currency_code,
      p_provider_transfer_id, v_payment.provider_charge_id, v_resolution.transfer_idempotency_key,
      v_resolution.eligibility_path, 'paid', now()
    ) on conflict (payment_intent_id) do update set
      provider_transfer_id = coalesce(private.stripe_job_transfers.provider_transfer_id, excluded.provider_transfer_id),
      status = 'paid', transferred_at = coalesce(private.stripe_job_transfers.transferred_at, now()), updated_at = now();
  end if;
  if p_provider_status = 'succeeded' and v_resolution.refund_amount_cents > 0 then
    insert into private.stripe_job_refunds(payment_intent_id, requested_by, environment, amount_cents, provider_refund_id, idempotency_key, reason_code, status)
    values (v_payment.id, v_resolution.financial_operator_id, p_environment, v_resolution.refund_amount_cents, p_provider_refund_id, v_resolution.refund_idempotency_key, 'reviewed_partial_resolution', 'succeeded')
    on conflict (environment, idempotency_key) do update set provider_refund_id = excluded.provider_refund_id, status = 'succeeded', updated_at = now();
  end if;
  update private.stripe_payment_resolutions set
    status = v_status, provider_transfer_id = p_provider_transfer_id,
    provider_refund_id = p_provider_refund_id, safe_failure_code = left(p_safe_failure_code, 120),
    executed_at = case when v_status = 'completed' then now() else executed_at end, updated_at = now()
  where id = v_resolution.id returning * into v_resolution;
  if v_status = 'completed' then
    update private.stripe_job_payment_intents set status = case when v_resolution.refund_amount_cents > 0 then 'partially_refunded' else 'transferred' end, updated_at = now() where id = v_payment.id;
    update public.job_contracts set status = 'completed', closed_at = now() where id = v_resolution.contract_id;
    update public.applications set status = 'completed', updated_at = now() where id = (select application_id from public.job_contracts where id = v_resolution.contract_id);
    update public.jobs set status = 'closed', updated_at = now() where id = (select job_id from public.job_contracts where id = v_resolution.contract_id);
    update public.job_arrival_handshakes set execution_state = 'completed', updated_at = now() where application_id = (select application_id from public.job_contracts where id = v_resolution.contract_id);
    update public.job_payment_obligations set status = 'due', became_due_at = coalesce(became_due_at, now()) where id = v_payment.obligation_id and status in ('pending_release', 'disputed');
    if v_resolution.dispute_id is not null then
      insert into public.payment_dispute_timeline(dispute_id, actor_id, event_type, event_summary)
      values (v_resolution.dispute_id, v_resolution.financial_operator_id, 'provider_resolution_completed', 'The approved server resolution completed through the payment provider.');
    end if;
  end if;
  insert into private.stripe_financial_audit_events(actor_id, environment, event_type, subject_type, subject_id, safe_reason_code, field_names)
  values (v_resolution.financial_operator_id, p_environment, 'resolution_provider_result', 'stripe_payment_resolution', v_resolution.id, v_status, array['status', 'provider_transfer_id', 'provider_refund_id']);
  return jsonb_build_object('ok', true, 'replayed', false, 'resolution_id', v_resolution.id, 'status', v_resolution.status);
end;
$$;

revoke all on function public.stripe_server_create_job_funding_quote_v1(uuid,uuid,uuid)
  from public, anon, authenticated;
grant execute on function public.stripe_server_create_job_funding_quote_v1(uuid,uuid,uuid)
  to service_role;
revoke all on function public.stripe_server_load_resolution_for_execution(uuid,uuid,text,uuid)
  from public, anon, authenticated;
grant execute on function public.stripe_server_load_resolution_for_execution(uuid,uuid,text,uuid)
  to service_role;
revoke all on function public.stripe_server_record_resolution_result(uuid,text,text,text,text,text)
  from public, anon, authenticated;
grant execute on function public.stripe_server_record_resolution_result(uuid,text,text,text,text,text)
  to service_role;
),
  status text not null default 'teen_requested'
    check (status in ('teen_requested','active','revoked','review_required')),
  teen_requested_at timestamptz not null default now(),
  guardian_accepted_at timestamptz,
  guardian_accepted_by uuid references auth.users(id) on delete restrict,
  revoked_at timestamptz,
  revoked_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check ((status = 'active') = (guardian_accepted_at is not null and revoked_at is null)),
  unique (teen_user_id, guardian_user_id, environment, consent_version)
);

create unique index stripe_guardian_payment_auth_active_teen_env
  on private.stripe_guardian_payment_authorizations(teen_user_id, environment)
  where status = 'active';

create table private.stripe_guardian_recipient_mappings (
  id uuid primary key default gen_random_uuid(),
  teen_user_id uuid not null references auth.users(id) on delete restrict,
  guardian_user_id uuid not null references auth.users(id) on delete restrict,
  connected_account_id uuid not null references private.stripe_connected_accounts(id) on delete restrict,
  authorization_id uuid not null references private.stripe_guardian_payment_authorizations(id) on delete restrict,
  environment text not null check (environment in ('test','live')),
  status text not null default 'active' check (status in ('active','revoked','review_required')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  revoked_at timestamptz,
  unique (teen_user_id, environment),
  check ((status = 'revoked') = (revoked_at is not null))
);

create index stripe_guardian_recipient_account_idx
  on private.stripe_guardian_recipient_mappings(connected_account_id, environment, status);
create index stripe_guardian_recipient_owner_idx
  on private.stripe_guardian_recipient_mappings(guardian_user_id, environment, status);

alter table private.stripe_guardian_payment_authorizations enable row level security;
alter table private.stripe_guardian_payment_authorizations force row level security;
alter table private.stripe_guardian_recipient_mappings enable row level security;
alter table private.stripe_guardian_recipient_mappings force row level security;

revoke all on private.stripe_guardian_payment_authorizations from public, anon, authenticated;
revoke all on private.stripe_guardian_recipient_mappings from public, anon, authenticated;
grant select, insert, update, delete on private.stripe_guardian_payment_authorizations to service_role;
grant select, insert, update, delete on private.stripe_guardian_recipient_mappings to service_role;

-- A teen must initiate payment-specific setup. An active Guardian Mode link alone
-- is not sufficient authorization to create a Stripe account or receive transfers.
create or replace function public.stripe_server_record_transfer(
  p_contract_id uuid, p_environment text, p_eligibility_path text,
  p_provider_transfer_id text, p_provider_status text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  control private.stripe_runtime_controls%rowtype;
  contract public.job_contracts%rowtype;
  payment private.stripe_job_payment_intents%rowtype;
  account private.stripe_connected_accounts%rowtype;
  transfer private.stripe_job_transfers%rowtype;
  mapped_status text;
  idempotency text;
begin
  perform private.require_stripe_service_role();
  if p_provider_transfer_id is null or p_provider_transfer_id !~ '^tr_[A-Za-z0-9]+$' then
    raise exception 'provider_transfer_reference_required';
  end if;
  select * into control from private.stripe_runtime_controls where singleton for share;
  if p_environment <> private.stripe_environment_for_mode(control.mode) then
    raise exception 'stripe_environment_mismatch';
  end if;
  if not control.stripe_transfers_enabled or not control.payouts_approved then
    raise exception 'stripe_transfers_disabled';
  end if;
  if p_environment = 'live' and (
    not control.stripe_live_mode_enabled or not control.live_owner_approved
  ) then raise exception 'stripe_live_disabled'; end if;

  select * into contract from public.job_contracts where id = p_contract_id for share;
  if contract.id is null then raise exception 'contract_not_found'; end if;
  select * into payment from private.stripe_job_payment_intents
   where contract_id = contract.id and environment = p_environment
   order by created_at desc limit 1 for update;
  if payment.id is null then raise exception 'payment_intent_not_found'; end if;

  -- Historical mapping is used only to reconcile the exact provider transfer.
  select connected.* into account
    from private.stripe_guardian_recipient_mappings mapping
    join private.stripe_connected_accounts connected
      on connected.id = mapping.connected_account_id
     and connected.user_id = mapping.guardian_user_id
     and connected.environment = mapping.environment
   where mapping.teen_user_id = contract.teen_id
     and mapping.environment = p_environment
   order by mapping.created_at desc
   limit 1;
  if account.id is null then raise exception 'guardian_destination_reconciliation_required'; end if;

  if p_eligibility_path not in ('mutual_completion_confirmed', 'completion_confirmed_after_review', 'completion_without_code_approved', 'partial_completion_approved', 'authorized_safety_exit_payment') then
    raise exception 'invalid_transfer_eligibility_path';
  end if;
  mapped_status := case p_provider_status
    when 'paid' then 'paid'
    when 'failed' then 'failed'
    else 'created'
  end;
  idempotency := p_environment || ':job:' || contract.id::text || ':transfer:1';

  insert into private.stripe_job_transfers(
    payment_intent_id, connected_account_id, environment, amount_cents, currency_code,
    provider_transfer_id, provider_source_charge_id, idempotency_key, eligibility_path,
    status, transferred_at
  ) values (
    payment.id, account.id, p_environment, payment.earnings_amount_cents,
    payment.currency_code, p_provider_transfer_id, payment.provider_charge_id,
    idempotency, p_eligibility_path, mapped_status,
    case when mapped_status in ('created','paid') then now() else null end
  )
  on conflict (payment_intent_id) do update set
    provider_transfer_id = excluded.provider_transfer_id,
    status = excluded.status,
    updated_at = now(),
    transferred_at = coalesce(private.stripe_job_transfers.transferred_at, excluded.transferred_at)
  where private.stripe_job_transfers.provider_transfer_id is null
     or private.stripe_job_transfers.provider_transfer_id = excluded.provider_transfer_id
  returning * into transfer;
  if transfer.id is null then raise exception 'stripe_transfer_reference_conflict'; end if;

  update private.stripe_job_payment_intents
     set status = case when mapped_status = 'failed' then 'transfer_failed' else 'transferred' end,
         updated_at = now()
   where id = payment.id;
  return jsonb_build_object('ok', true, 'transfer_record_id', transfer.id, 'status', transfer.status);
end;
$$;

revoke all on function public.stripe_server_record_transfer(uuid,text,text,text,text)
  from public, anon, authenticated;
grant execute on function public.stripe_server_record_transfer(uuid,text,text,text,text)
  to service_role;

-- Route tip disputes/refunds through the same lease- and hash-protected webhook observer.

create or replace function public.stripe_server_finish_webhook_observation_v3(
  p_environment text, p_provider_event_id text, p_lease_token uuid, p_observation jsonb
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_event private.stripe_webhook_events%rowtype;
  v_payment private.stripe_job_payment_intents%rowtype;
  v_tip private.stripe_tip_attempts%rowtype;
  v_tip_transfer private.stripe_tip_transfers%rowtype;
  v_transfer private.stripe_job_transfers%rowtype;
  v_result jsonb;
  v_status text := 'processed';
  v_code text := 'stripe_provider_state_synchronized';
  v_kind text := p_observation->>'kind';
  v_id text := p_observation->>'id';
  v_account text := p_observation->>'account';
  v_state text := p_observation->>'state';
  v_amount integer := (p_observation->>'amount')::integer;
  v_currency text := p_observation->>'currency';
  v_failure text := p_observation->>'failure';
  v_reversed integer := (p_observation->>'reversed')::integer;
  v_hash text;
  v_recipient text;
begin
  perform private.require_stripe_service_role();
  select * into v_event from private.stripe_webhook_events
  where environment = p_environment and provider_event_id = p_provider_event_id for update;
  if v_event.id is null or v_event.observation_resource_key is null or p_lease_token is null
     or v_event.processing_status is distinct from 'received'
     or v_event.processing_lease_token is distinct from p_lease_token
     or v_event.processing_lease_until is null or v_event.processing_lease_until <= clock_timestamp()
  then raise exception 'stripe_webhook_claim_no_longer_active'; end if;

  if p_observation is null then
    v_status := 'failed';
    v_code := 'webhook_processing_retry_required';
  elsif v_kind in ('ignored', 'recorded') then
    v_status := case when v_kind = 'ignored' then 'ignored' else 'processed' end;
    v_code := p_observation->>'code';
    if v_code is null or v_code !~ '^[a-z_]{8,90}$' then raise exception 'invalid_webhook_outcome'; end if;
  else
    if v_kind is null or v_id is null or v_state is null or
       v_event.observation_resource_key <> v_kind || ':' ||
        (case when v_kind = 'account' then v_id else coalesce(v_account, 'platform') end) || ':' || v_id
    then raise exception 'stripe_webhook_observation_identity_mismatch'; end if;
    v_hash := encode(sha256(convert_to(p_observation::text, 'UTF8')), 'hex');
    if exists (
      select 1 from private.stripe_webhook_observations
      where environment = p_environment and resource_key = v_event.observation_resource_key and state_sha256 = v_hash
    ) then
      v_code := 'stripe_provider_state_already_applied';
    else
      case v_kind
      when 'payment' then
        if p_observation->>'tip' is not null then
          v_result := public.stripe_server_apply_tip_event_v1(
            (p_observation->>'tip')::uuid, v_id, v_state, v_amount, v_currency
          );
        else
          select * into v_payment from private.stripe_job_payment_intents
          where environment = p_environment and provider_payment_intent_id = v_id for update;
          if not found then raise exception 'stripe_payment_intent_not_found'; end if;
          if v_amount is distinct from v_payment.total_amount_cents or v_currency is distinct from v_payment.currency_code
          then raise exception 'stripe_payment_amount_or_currency_mismatch'; end if;
          -- A replayed success must not reset a refunded, disputed, or settled payment to funded.
          if v_payment.normalized_state = 'SUCCEEDED' then
            v_result := jsonb_build_object('ok', true);
            v_code := 'stripe_payment_already_funded_preserved';
          else
            v_result := public.stripe_server_apply_payment_event_v2(
              p_environment, p_provider_event_id, v_state, v_id, p_observation->>'charge', v_amount, v_currency, v_failure
            );
          end if;
        end if;
      when 'account' then
        v_result := public.stripe_server_record_connected_account_status(
          v_id, p_environment, v_state, (p_observation->>'submitted')::boolean,
          (p_observation->>'charges')::boolean, (p_observation->>'payouts')::boolean,
          p_observation->>'transfers', p_observation->>'requirements', p_observation->>'guardian',
          p_observation->>'disabled', p_observation->>'country', p_observation->>'currency'
        );
      when 'dispute' then
        if p_observation->>'tip' is not null then
          select * into v_tip from private.stripe_tip_attempts
          where id = (p_observation->>'tip')::uuid
            and environment = p_environment
            and provider_payment_intent_id = p_observation->>'payment'
          for update;
          if not found then raise exception 'stripe_tip_dispute_payment_not_found'; end if;
          if v_amount is null or v_amount <= 0 or v_amount > v_tip.amount_cents
             or v_currency is distinct from v_tip.currency_code then
            raise exception 'stripe_tip_dispute_value_or_payment_mismatch';
          end if;
          if exists (
            select 1 from private.stripe_tip_disputes d
            where d.environment = p_environment and d.provider_dispute_id = v_id
              and (d.tip_attempt_id is distinct from v_tip.id
                or d.amount_cents is distinct from v_amount
                or d.currency_code is distinct from v_currency)
          ) then raise exception 'stripe_tip_dispute_value_or_payment_mismatch'; end if;
          insert into private.stripe_tip_disputes(
            tip_attempt_id, environment, provider_dispute_id, amount_cents,
            currency_code, status, reason_code, evidence_due_at, closed_at
          ) values (
            v_tip.id, p_environment, v_id, v_amount, v_currency, v_state,
            left(p_observation->>'reason', 120),
            (p_observation->>'evidenceDue')::timestamptz,
            case when v_state in ('won','lost','closed') then statement_timestamp() else null end
          )
          on conflict (environment, provider_dispute_id) do update set
            status = excluded.status,
            reason_code = excluded.reason_code,
            evidence_due_at = excluded.evidence_due_at,
            closed_at = excluded.closed_at,
            updated_at = statement_timestamp();
          v_result := jsonb_build_object('ok', true, 'tip_attempt_id', v_tip.id);
        else
          select * into v_payment from private.stripe_job_payment_intents
          where environment = p_environment and provider_payment_intent_id = p_observation->>'payment' for update;
          if not found then raise exception 'stripe_payment_intent_not_found'; end if;
          if exists (
            select 1 from private.stripe_job_disputes d
            where d.environment = p_environment and d.provider_dispute_id = v_id
              and (d.payment_intent_id is distinct from v_payment.id or d.amount_cents is distinct from v_amount
                or d.currency_code is distinct from v_currency)
          ) then raise exception 'stripe_dispute_value_or_payment_mismatch'; end if;
          v_result := public.stripe_server_apply_dispute_event(
            p_environment, p_provider_event_id, p_observation->>'payment', v_id,
            v_amount, v_currency, v_state, p_observation->>'reason', (p_observation->>'evidenceDue')::timestamptz
          );
          perform private.stripe_webhook_set_payment_summary_v1(v_payment.id, v_payment.status);
        end if;
      when 'transfer' then
        if p_observation->>'tip' is not null then
          select * into v_tip_transfer from private.stripe_tip_transfers
          where environment = p_environment and provider_transfer_id = v_id
          for update;
          if not found then raise exception 'stripe_tip_transfer_not_found'; end if;
          if v_tip_transfer.tip_attempt_id is distinct from (p_observation->>'tip')::uuid then
            raise exception 'stripe_tip_transfer_reference_mismatch';
          end if;
          select provider_account_id into v_recipient from private.stripe_connected_accounts
          where environment = p_environment and id = v_tip_transfer.connected_account_id;
          if v_recipient is null or v_recipient is distinct from (p_observation->>'destination')
             or v_amount is distinct from v_tip_transfer.amount_cents
             or v_currency is distinct from v_tip_transfer.currency_code
             or v_reversed is null
             or v_reversed not between coalesce(v_tip_transfer.amount_reversed_cents, 0) and v_tip_transfer.amount_cents
             or v_state is distinct from (case when v_reversed = v_amount then 'reversed'
                 when v_reversed > 0 then 'partially_reversed' else 'paid' end)
          then raise exception 'stripe_tip_transfer_value_or_recipient_mismatch'; end if;
          update private.stripe_tip_transfers
             set status = v_state,
                 amount_reversed_cents = v_reversed,
                 updated_at = statement_timestamp()
           where id = v_tip_transfer.id;
          v_result := jsonb_build_object('ok', true, 'tip_transfer_id', v_tip_transfer.id);
        else
          select * into v_transfer from private.stripe_job_transfers
          where environment = p_environment and provider_transfer_id = v_id for update;
          if not found then raise exception 'stripe_transfer_not_found'; end if;
          select provider_account_id into v_recipient from private.stripe_connected_accounts
          where environment = p_environment and id = v_transfer.connected_account_id;
          if v_recipient is null or v_recipient is distinct from (p_observation->>'destination')
             or v_amount is distinct from v_transfer.amount_cents or v_currency is distinct from v_transfer.currency_code
             or v_reversed is null or v_reversed not between coalesce(v_transfer.amount_reversed_cents, 0) and v_transfer.amount_cents
             or v_state is distinct from (case when v_reversed = v_amount then 'reversed'
                 when v_reversed > 0 then 'partially_reversed' else 'paid' end)
          then raise exception 'stripe_transfer_value_or_recipient_mismatch'; end if;
          -- Never reopen an obligation or erase a dispute merely because a transfer was reversed.
          update private.stripe_job_transfers set status = v_state, amount_reversed_cents = v_reversed,
            transferred_at = coalesce(transferred_at, statement_timestamp()),
            reversed_at = case when v_reversed > 0 then coalesce(reversed_at, statement_timestamp()) else reversed_at end,
            updated_at = statement_timestamp()
          where id = v_transfer.id;
          v_result := jsonb_build_object('ok', true);
        end if;
      when 'payout' then
        if exists (
          select 1 from private.stripe_payout_events p join private.stripe_connected_accounts a on a.id = p.connected_account_id
          where p.environment = p_environment and p.provider_payout_id = v_id
            and (a.provider_account_id is distinct from v_account or p.amount_cents is distinct from v_amount
              or p.currency_code is distinct from v_currency)
        ) then raise exception 'stripe_payout_value_or_recipient_mismatch'; end if;
        v_result := public.stripe_server_apply_payout_event(
          p_environment, p_provider_event_id, v_account, v_id, v_amount, v_currency, v_state,
          'unknown', null, (p_observation->>'arrival')::timestamptz, v_failure
        );
      when 'refund' then
        if p_observation->>'tip' is not null then
          select * into v_tip from private.stripe_tip_attempts
          where id = (p_observation->>'tip')::uuid
            and environment = p_environment
            and provider_payment_intent_id = p_observation->>'payment'
          for update;
          if not found then raise exception 'stripe_tip_refund_payment_not_found'; end if;
          if v_amount is null or v_amount <= 0 or v_amount > v_tip.amount_cents
             or v_currency is distinct from v_tip.currency_code then
            raise exception 'stripe_tip_refund_value_or_payment_mismatch';
          end if;
          if exists (
            select 1 from private.stripe_tip_refunds r
            where r.environment = p_environment and r.provider_refund_id = v_id
              and (r.tip_attempt_id is distinct from v_tip.id
                or r.amount_cents is distinct from v_amount
                or r.currency_code is distinct from v_currency)
          ) then raise exception 'stripe_tip_refund_value_or_payment_mismatch'; end if;
          insert into private.stripe_tip_refunds(
            tip_attempt_id, environment, provider_refund_id, amount_cents,
            currency_code, status, failure_reason, closed_at
          ) values (
            v_tip.id, p_environment, v_id, v_amount, v_currency, v_state,
            v_failure,
            case when v_state in ('succeeded','failed','canceled') then statement_timestamp() else null end
          )
          on conflict (environment, provider_refund_id) do update set
            status = excluded.status,
            failure_reason = excluded.failure_reason,
            closed_at = excluded.closed_at,
            updated_at = statement_timestamp();
          v_result := jsonb_build_object('ok', true, 'tip_attempt_id', v_tip.id);
        else
          select * into v_payment from private.stripe_job_payment_intents
          where environment = p_environment and provider_payment_intent_id = p_observation->>'payment' for update;
          if not found then raise exception 'stripe_payment_intent_not_found'; end if;
          v_result := public.stripe_server_apply_refund_event(
            p_environment, p_provider_event_id, p_observation->>'payment', v_id,
            v_amount, v_currency, v_state, v_failure
          );
          perform private.stripe_webhook_set_payment_summary_v1(v_payment.id, v_payment.status);
        end if;
      else
        raise exception 'stripe_webhook_observation_unsupported';
      end case;
      if v_result->>'ok' is distinct from 'true' then raise exception 'stripe_webhook_apply_not_acknowledged'; end if;
      insert into private.stripe_webhook_observations(environment, resource_key, state_sha256)
      values (p_environment, v_event.observation_resource_key, v_hash)
      on conflict (environment, resource_key) do update set
        state_sha256 = excluded.state_sha256, last_applied_at = statement_timestamp();
    end if;
  end if;

  update private.stripe_webhook_events set processing_status = v_status, safe_failure_code = v_code,
    processed_at = statement_timestamp(), processing_lease_token = null, processing_lease_until = null
  where id = v_event.id;
  return jsonb_build_object('ok', true, 'processing_status', v_status, 'code', v_code);
end;
$$;

revoke all on function public.stripe_server_finish_webhook_observation_v3(text,text,uuid,jsonb)
  from public, anon, authenticated;
grant execute on function public.stripe_server_finish_webhook_observation_v3(text,text,uuid,jsonb)
  to service_role;

