-- Clean-schema Guardian consent columns and invite acceptance throttling.
-- In the clean chain guardian_links is a security-invoker view over
-- guardian_connections. Production uses a physical guardian_links table, so
-- only the view-backed layout receives these compatibility columns/function.

do $guardian_consent_columns$
declare
  link_kind "char";
begin
  select relkind into link_kind
  from pg_class
  where oid = to_regclass('public.guardian_links');

  if link_kind = 'v' then
    execute 'alter table public.guardian_connections
      add column if not exists teen_consent_at timestamptz,
      add column if not exists guardian_consent_at timestamptz';

    -- SELECT * views keep their original column list after ALTER TABLE.
    execute 'create or replace view public.guardian_links
      with (security_invoker = true)
      as select * from public.guardian_connections';
  end if;
end
$guardian_consent_columns$;

create table if not exists private.guardian_invite_accept_limits (
  user_id uuid not null references auth.users(id) on delete cascade,
  window_started_at timestamptz not null,
  attempt_count integer not null default 0 check (attempt_count >= 0),
  created_at timestamptz not null default now(),
  primary key (user_id, window_started_at)
);

alter table private.guardian_invite_accept_limits enable row level security;
alter table private.guardian_invite_accept_limits force row level security;
revoke all on table private.guardian_invite_accept_limits from public, anon, authenticated;
grant select, insert, update, delete on table private.guardian_invite_accept_limits to service_role;

do $guardian_invite_function$
declare
  link_kind "char";
begin
  select relkind into link_kind
  from pg_class
  where oid = to_regclass('public.guardian_links');

  if link_kind = 'v' then
    execute $ddl$
      create or replace function public.create_guardian_invite_v2(p_invite_email text default null)
      returns jsonb
      language plpgsql
      security definer
      set search_path = ''
      as $body$
      declare
        v_teen_id uuid := auth.uid();
        v_teen_profile public.profiles%rowtype;
        v_code text;
        v_code_hash bytea;
        v_link_id uuid;
        v_invite_limit integer;
        v_expires_at timestamptz := now() + interval '7 days';
        v_email text := nullif(lower(btrim(coalesce(p_invite_email, ''))), '');
      begin
        if v_teen_id is null then
          return jsonb_build_object('ok', false, 'code', 'authentication_required');
        end if;
        select * into v_teen_profile from public.profiles where id = v_teen_id for update;
        if not found or v_teen_profile.role::text <> 'teen'
           or v_teen_profile.date_of_birth is null
           or extract(year from age(current_date, v_teen_profile.date_of_birth)) not between 13 and 17 then
          return jsonb_build_object('ok', false, 'code', 'active_teen_account_required');
        end if;
        if v_email is not null
           and (char_length(v_email) > 254 or v_email !~ '^[^[:space:]@]+@[^[:space:]@]+[.][^[:space:]@]+$') then
          return jsonb_build_object('ok', false, 'code', 'guardian_email_invalid');
        end if;
        select count(*) into v_invite_limit
        from private.guardian_invite_codes
        where teen_user_id = v_teen_id and created_at > now() - interval '24 hours';
        if v_invite_limit >= 3 then
          return jsonb_build_object('ok', false, 'code', 'guardian_invite_limit_reached');
        end if;
        update public.guardian_connections
        set status = 'revoked', updated_at = now()
        where teen_id = v_teen_id and status = 'invited';

        v_code := encode(extensions.gen_random_bytes(32), 'hex');
        v_code_hash := extensions.digest(convert_to(lower(v_code), 'utf8'), 'sha256');
        insert into public.guardian_connections (
          teen_id, status, invite_code, invite_code_hash, invited_email,
          invite_expires_at, last_sent_at, teen_consent_at
        ) values (
          v_teen_id, 'invited',
          upper(substr(encode(extensions.gen_random_bytes(16), 'hex'), 1, 24)),
          v_code_hash, v_email, v_expires_at, now(), now()
        ) returning id into v_link_id;
        insert into private.guardian_invite_codes (
          guardian_link_id, teen_user_id, code_sha256, invited_email, expires_at
        ) values (
          v_link_id, v_teen_id, encode(v_code_hash, 'hex'), v_email, v_expires_at
        );
        update public.profiles
        set guardian_setup_status = 'invite_pending', updated_at = now()
        where id = v_teen_id;
        return jsonb_build_object(
          'ok', true, 'link_id', v_link_id, 'invite_code', upper(v_code),
          'expires_at', v_expires_at, 'delivery', 'share_code_with_guardian'
        );
      end;
      $body$;
    $ddl$;
  elsif link_kind in ('r', 'p') then
    execute $ddl$
      create or replace function public.create_guardian_invite_v2(p_invite_email text default null)
      returns jsonb
      language plpgsql
      security definer
      set search_path = ''
      as $body$
      declare
        v_teen_id uuid := auth.uid();
        v_teen_profile public.profiles%rowtype;
        v_code text;
        v_link_id uuid;
        v_invite_limit integer;
        v_expires_at timestamptz := now() + interval '7 days';
        v_email text := nullif(lower(btrim(coalesce(p_invite_email, ''))), '');
      begin
        if v_teen_id is null then
          return jsonb_build_object('ok', false, 'code', 'authentication_required');
        end if;
        select * into v_teen_profile from public.profiles where id = v_teen_id for update;
        if not found or v_teen_profile.role::text <> 'teen'
           or v_teen_profile.date_of_birth is null
           or extract(year from age(current_date, v_teen_profile.date_of_birth)) not between 13 and 17 then
          return jsonb_build_object('ok', false, 'code', 'active_teen_account_required');
        end if;
        if v_email is not null
           and (char_length(v_email) > 254 or v_email !~ '^[^[:space:]@]+@[^[:space:]@]+[.][^[:space:]@]+$') then
          return jsonb_build_object('ok', false, 'code', 'guardian_email_invalid');
        end if;
        select count(*) into v_invite_limit
        from private.guardian_invite_codes
        where teen_user_id = v_teen_id and created_at > now() - interval '24 hours';
        if v_invite_limit >= 3 then
          return jsonb_build_object('ok', false, 'code', 'guardian_invite_limit_reached');
        end if;
        update public.guardian_links
        set status = 'revoked', updated_at = now()
        where teen_user_id = v_teen_id and status = 'pending';

        v_code := encode(extensions.gen_random_bytes(32), 'hex');
        insert into public.guardian_links (
          teen_user_id, guardian_user_id, status, initiated_by, teen_consent_at
        ) values (
          v_teen_id, null, 'pending', v_teen_id, now()
        ) returning id into v_link_id;
        insert into private.guardian_invite_codes (
          guardian_link_id, teen_user_id, code_sha256, invited_email, expires_at
        ) values (
          v_link_id, v_teen_id,
          encode(extensions.digest(convert_to(lower(v_code), 'utf8'), 'sha256'), 'hex'),
          v_email, v_expires_at
        );
        update public.profiles
        set guardian_setup_status = 'invite_pending', updated_at = now()
        where id = v_teen_id;
        return jsonb_build_object(
          'ok', true, 'link_id', v_link_id, 'invite_code', upper(v_code),
          'expires_at', v_expires_at, 'delivery', 'share_code_with_guardian'
        );
      end;
      $body$;
    $ddl$;
  else
    raise exception 'guardian_links_relation_missing_or_unsupported';
  end if;
end
$guardian_invite_function$;