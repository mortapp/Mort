-- Only active, email-confirmed adult Guardian accounts may accept invitations
-- or read a linked teen's guardian-only records.

-- The 2026-09 invite-hardening migration intentionally changed this RPC
-- from UUID to JSONB so failed guesses could be rate-limited without raising.
-- This consent-bound workflow returns structured JSONB so failed attempts commit their rate-limit counters.
-- PostgreSQL cannot change a function's return type with CREATE OR REPLACE.
drop function if exists public.accept_guardian_invite(text);

CREATE FUNCTION public.accept_guardian_invite(p_invite_code text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_guardian_id uuid := auth.uid();
  guardian_profile public.profiles%rowtype;
  auth_email text;
  invite private.guardian_invite_codes%rowtype;
  link_row jsonb;
  code_hash text;
  window_start timestamptz := date_trunc('hour', now());
  attempts integer;
  link_kind "char";
  link_relation regclass;
  guardian_column text;
  teen_column text;
  expected_pending_status text;
  link_status text;
  link_guardian_id uuid;
  link_teen_id uuid;
  active_link_exists boolean;
begin
  if v_guardian_id is null then
    return jsonb_build_object('ok', false, 'code', 'authentication_required');
  end if;

  -- Return normally on every rejected attempt so the rate-limit write commits.
  insert into private.guardian_invite_accept_limits(user_id, window_started_at, attempt_count)
  values (v_guardian_id, window_start, 1)
  on conflict (user_id, window_started_at) do update
  set attempt_count = private.guardian_invite_accept_limits.attempt_count + 1
  returning attempt_count into attempts;

  if attempts > 10 then
    return jsonb_build_object(
      'ok', false,
      'code', 'guardian_invite_accept_rate_limit_reached',
      'message', 'Too many attempts. Please wait a while before trying again.'
    );
  end if;

  select * into guardian_profile
  from public.profiles
  where id = v_guardian_id
  for update;

  if not found
     or guardian_profile.role::text <> 'guardian'
     or guardian_profile.account_status <> 'active'
     or guardian_profile.date_of_birth is null
     or extract(year from age(current_date, guardian_profile.date_of_birth)) < 18 then
    return jsonb_build_object('ok', false, 'code', 'adult_guardian_account_required');
  end if;

  select lower(u.email) into auth_email
  from auth.users u
  where u.id = v_guardian_id;

  if not exists (
    select 1 from auth.users u
    where u.id = v_guardian_id and u.email_confirmed_at is not null
  ) then
    return jsonb_build_object('ok', false, 'code', 'guardian_email_confirmation_required');
  end if;

  if p_invite_code is null or p_invite_code !~* '^[a-f0-9]{64}$' then
    return jsonb_build_object('ok', false, 'code', 'guardian_invite_invalid_or_expired');
  end if;

  code_hash := encode(
    extensions.digest(convert_to(lower(btrim(p_invite_code)), 'utf8'), 'sha256'),
    'hex'
  );

  select * into invite
  from private.guardian_invite_codes
  where code_sha256 = code_hash
    and consumed_at is null
    and expires_at > now()
  for update;

  if not found
     or (invite.invited_email is not null and invite.invited_email <> coalesce(auth_email, '')) then
    return jsonb_build_object('ok', false, 'code', 'guardian_invite_invalid_or_expired');
  end if;

  select relkind into link_kind
  from pg_class
  where oid = to_regclass('public.guardian_links');

  if link_kind in ('r', 'p') then
    link_relation := 'public.guardian_links'::regclass;
    guardian_column := 'guardian_user_id';
    teen_column := 'teen_user_id';
    expected_pending_status := 'pending';
  elsif link_kind = 'v'
        and to_regclass('public.guardian_connections') is not null then
    link_relation := 'public.guardian_connections'::regclass;
    guardian_column := 'guardian_id';
    teen_column := 'teen_id';
    expected_pending_status := 'invited';
  else
    return jsonb_build_object('ok', false, 'code', 'guardian_link_schema_unavailable');
  end if;

  execute format(
    'select to_jsonb(link_row) from %s link_row where id = $1 for update',
    link_relation
  )
  into link_row
  using invite.guardian_link_id;

  if link_row is null then
    return jsonb_build_object('ok', false, 'code', 'guardian_invite_invalid_or_expired');
  end if;

  link_status := link_row->>'status';
  link_guardian_id := coalesce(
    nullif(link_row->>'guardian_user_id', ''),
    nullif(link_row->>'guardian_id', '')
  )::uuid;
  link_teen_id := coalesce(
    nullif(link_row->>'teen_user_id', ''),
    nullif(link_row->>'teen_id', '')
  )::uuid;

  if link_status <> expected_pending_status
     or link_guardian_id is not null
     or link_teen_id is null
     or link_teen_id = v_guardian_id
     or nullif(link_row->>'teen_consent_at', '') is null then
    return jsonb_build_object('ok', false, 'code', 'guardian_invite_invalid_or_expired');
  end if;

  execute format(
    'select exists (select 1 from %s active_link where %I = $1 and status = $2)',
    link_relation,
    teen_column
  )
  into active_link_exists
  using link_teen_id, 'active';

  if active_link_exists then
    return jsonb_build_object('ok', false, 'code', 'guardian_link_already_exists');
  end if;

  if link_kind = 'v' then
    update public.guardian_connections
    set guardian_id = v_guardian_id,
        status = 'active',
        guardian_consent_at = now(),
        accepted_at = now(),
        updated_at = now()
    where id = invite.guardian_link_id;
  else
    execute format(
      'update %s set %I = $1, status = $2, guardian_consent_at = now(), updated_at = now() where id = $3',
      link_relation,
      guardian_column
    )
    using v_guardian_id, 'active', invite.guardian_link_id;
  end if;

  update private.guardian_invite_codes
  set consumed_at = now()
  where id = invite.id;

  update public.profiles
  set guardian_setup_status = 'linked', updated_at = now()
  where id = link_teen_id;

  return jsonb_build_object('ok', true, 'link_id', invite.guardian_link_id);
end;
$function$
;

-- DROP/CREATE resets privileges. Keep the intended authenticated client RPC
-- and trusted service role, while denying anonymous/public execution.
revoke all on function public.accept_guardian_invite(text) from public, anon;
grant execute on function public.accept_guardian_invite(text) to authenticated, service_role;


-- guardian_links is a physical table in the production schema but a
-- security-invoker compatibility view over guardian_connections in a clean
-- replay. RLS policies belong on the underlying table, never on the view.
do $guardian_policy$
declare
  link_kind "char";
  connection_kind "char";
begin
  select relkind into link_kind
  from pg_class
  where oid = to_regclass('public.guardian_links');

  if link_kind in ('r', 'p') then
    execute 'drop policy if exists guardian_links_select_participants_or_staff on public.guardian_links';
    execute $policy$
      create policy guardian_links_select_participants_or_staff
      on public.guardian_links
      for select to authenticated
      using (
        teen_user_id = (select auth.uid())
        or (
          guardian_user_id = (select auth.uid())
          and exists (
            select 1 from public.profiles as guardian_profile
            where guardian_profile.id = (select auth.uid())
              and guardian_profile.role::text = 'guardian'
              and guardian_profile.account_status = 'active'
              and guardian_profile.date_of_birth is not null
              and extract(year from age(current_date, guardian_profile.date_of_birth)) >= 18
          )
        )
        or private.has_staff_role(ARRAY['admin'::public.mort_role, 'moderator'::public.mort_role])
      )
    $policy$;
  elsif link_kind = 'v' then
    select relkind into connection_kind
    from pg_class
    where oid = to_regclass('public.guardian_connections');

    if connection_kind not in ('r', 'p') then
      raise exception 'guardian_links_view_base_table_required';
    end if;

    -- Remove the older permissive participant/invite-email policy. PostgreSQL
    -- combines permissive policies with OR, so leaving it would defeat this
    -- adult-account eligibility check.
    execute 'drop policy if exists guardian_connections_select on public.guardian_connections';
    execute 'drop policy if exists guardian_connections_select_participants_or_staff on public.guardian_connections';
    execute $policy$
      create policy guardian_connections_select_participants_or_staff
      on public.guardian_connections
      for select to authenticated
      using (
        teen_id = (select auth.uid())
        or (
          guardian_id = (select auth.uid())
          and exists (
            select 1 from public.profiles as guardian_profile
            where guardian_profile.id = (select auth.uid())
              and guardian_profile.role::text = 'guardian'
              and guardian_profile.account_status = 'active'
              and guardian_profile.date_of_birth is not null
              and extract(year from age(current_date, guardian_profile.date_of_birth)) >= 18
          )
        )
        or private.has_staff_role(ARRAY['admin'::public.mort_role, 'moderator'::public.mort_role])
      )
    $policy$;
  else
    raise exception 'guardian_links_relation_missing_or_unsupported';
  end if;
end
$guardian_policy$;

DROP POLICY IF EXISTS guardian_preferences_select_participants ON public.guardian_preferences;
CREATE POLICY guardian_preferences_select_participants ON public.guardian_preferences
FOR SELECT TO authenticated
USING (
  EXISTS (
    SELECT 1 FROM public.guardian_links AS link
    WHERE link.id = guardian_preferences.link_id
      AND link.status = 'active'
      AND nullif(to_jsonb(link)->>'teen_consent_at', '') IS NOT NULL
      AND nullif(to_jsonb(link)->>'guardian_consent_at', '') IS NOT NULL
      AND (
        coalesce(nullif(to_jsonb(link)->>'teen_user_id', ''), nullif(to_jsonb(link)->>'teen_id', ''))::uuid = (SELECT auth.uid())
        OR (
          coalesce(nullif(to_jsonb(link)->>'guardian_user_id', ''), nullif(to_jsonb(link)->>'guardian_id', ''))::uuid = (SELECT auth.uid())
          AND EXISTS (
            SELECT 1 FROM public.profiles AS guardian_profile
            WHERE guardian_profile.id = (SELECT auth.uid())
              AND guardian_profile.role::text = 'guardian'
              AND guardian_profile.account_status = 'active'
              AND guardian_profile.date_of_birth IS NOT NULL
              AND extract(year FROM age(current_date, guardian_profile.date_of_birth)) >= 18
          )
        )
      )
  )
);


-- Only the teen who initiated the link may change Guardian Mode preferences,
-- and only after both parties have recorded consent on an active link.
DROP POLICY IF EXISTS guardian_preferences_update_teen ON public.guardian_preferences;
CREATE POLICY guardian_preferences_update_teen ON public.guardian_preferences
FOR UPDATE TO authenticated
USING (
  private.has_staff_role(ARRAY['admin'::public.mort_role])
  OR EXISTS (
    SELECT 1 FROM public.guardian_links AS link
    WHERE link.id = guardian_preferences.link_id
      AND link.status = 'active'
      AND nullif(to_jsonb(link)->>'teen_consent_at', '') IS NOT NULL
      AND nullif(to_jsonb(link)->>'guardian_consent_at', '') IS NOT NULL
      AND coalesce(nullif(to_jsonb(link)->>'teen_user_id', ''), nullif(to_jsonb(link)->>'teen_id', ''))::uuid = (SELECT auth.uid())
  )
)
WITH CHECK (
  private.has_staff_role(ARRAY['admin'::public.mort_role])
  OR EXISTS (
    SELECT 1 FROM public.guardian_links AS link
    WHERE link.id = guardian_preferences.link_id
      AND link.status = 'active'
      AND nullif(to_jsonb(link)->>'teen_consent_at', '') IS NOT NULL
      AND nullif(to_jsonb(link)->>'guardian_consent_at', '') IS NOT NULL
      AND coalesce(nullif(to_jsonb(link)->>'teen_user_id', ''), nullif(to_jsonb(link)->>'teen_id', ''))::uuid = (SELECT auth.uid())
  )
);

DROP POLICY IF EXISTS safety_pings_select_authorized_parties ON public.safety_pings;
CREATE POLICY safety_pings_select_authorized_parties ON public.safety_pings
FOR SELECT TO authenticated
USING (
  teen_id = (SELECT auth.uid())
  OR (
    EXISTS (
      SELECT 1
      FROM public.guardian_links AS link
      LEFT JOIN public.guardian_preferences AS preferences ON preferences.link_id = link.id
      WHERE coalesce(nullif(to_jsonb(link)->>'teen_user_id', ''), nullif(to_jsonb(link)->>'teen_id', ''))::uuid = safety_pings.teen_id
        AND coalesce(nullif(to_jsonb(link)->>'guardian_user_id', ''), nullif(to_jsonb(link)->>'guardian_id', ''))::uuid = (SELECT auth.uid())
        AND link.status = 'active'
        AND nullif(to_jsonb(link)->>'teen_consent_at', '') IS NOT NULL
        AND nullif(to_jsonb(link)->>'guardian_consent_at', '') IS NOT NULL
        AND coalesce(preferences.safety_ping_alerts, true)
        AND EXISTS (
          SELECT 1 FROM public.profiles AS guardian_profile
          WHERE guardian_profile.id = (SELECT auth.uid())
            AND guardian_profile.role::text = 'guardian'
            AND guardian_profile.account_status = 'active'
            AND guardian_profile.date_of_birth IS NOT NULL
            AND extract(year FROM age(current_date, guardian_profile.date_of_birth)) >= 18
        )
    )
  )
  OR private.has_staff_role(ARRAY['admin'::public.mort_role, 'moderator'::public.mort_role])
);
