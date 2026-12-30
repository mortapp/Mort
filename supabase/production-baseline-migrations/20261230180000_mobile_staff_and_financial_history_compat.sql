-- Mobile staff moderation and participant financial-history compatibility.
-- Pending explicit production approval. Do not apply from this branch.
-- Forward-only. Does not drop objects, disable RLS, change ages 13-17,
-- or add guardian approve/decline permissions.
--
-- Production job statuses are draft/open/paused/filled/in_progress/completed/
-- cancelled/under_review. Review rows are rating-only and must stay approved.
-- Financial history reads only the caller's own Stripe rows and never returns
-- provider customer, account, or payment-intent identifiers.

create or replace function public.admin_moderate_job(
  p_job_id uuid,
  p_action text,
  p_reason_code text,
  p_note text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_job public.jobs%rowtype;
  v_action text := lower(btrim(coalesce(p_action, '')));
  v_reason text := lower(btrim(coalesce(p_reason_code, '')));
begin
  if auth.uid() is null
     or not private.has_staff_role(array['admin', 'moderator']::public.mort_role[]) then
    return jsonb_build_object('ok', false, 'code', 'content_moderator_required');
  end if;
  if v_action <> 'reject' then
    return jsonb_build_object('ok', false, 'code', 'job_moderation_action_invalid');
  end if;
  if v_reason not in (
    'prohibited_job', 'scam_fraud', 'unsafe_contact', 'harassment',
    'child_safety', 'duplicate_spam', 'policy_violation'
  ) then
    return jsonb_build_object('ok', false, 'code', 'job_moderation_reason_code_invalid');
  end if;
  if char_length(btrim(coalesce(p_note, ''))) not between 10 and 1000 then
    return jsonb_build_object('ok', false, 'code', 'job_moderation_note_required');
  end if;

  select * into v_job from public.jobs where id = p_job_id for update;
  if v_job.id is null then
    return jsonb_build_object('ok', false, 'code', 'job_not_found');
  end if;
  if v_job.status not in (
    'draft'::public.mort_job_status,
    'open'::public.mort_job_status,
    'paused'::public.mort_job_status,
    'under_review'::public.mort_job_status
  ) then
    return jsonb_build_object('ok', false, 'code', 'job_rejection_state_invalid');
  end if;

  update public.jobs
  set status = 'cancelled'::public.mort_job_status,
      applications_open = false,
      updated_at = now()
  where id = v_job.id;

  insert into public.admin_audit_log (
    actor_id, action, target_type, target_id, reason, metadata
  ) values (
    auth.uid(),
    'reasoned_job_reject',
    'jobs',
    v_job.id::text,
    btrim(p_note),
    jsonb_build_object(
      'previous_status', v_job.status,
      'new_status', 'cancelled',
      'reason_code', v_reason
    )
  );

  return jsonb_build_object(
    'ok', true,
    'job_id', v_job.id,
    'status', 'cancelled',
    'action', v_action
  );
end;
$$;

create or replace function public.admin_moderate_review(
  p_review_id uuid,
  p_action text,
  p_reason_code text,
  p_note text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_review public.reviews%rowtype;
  v_action text := lower(btrim(coalesce(p_action, '')));
  v_reason text := lower(btrim(coalesce(p_reason_code, '')));
begin
  if auth.uid() is null
     or not private.has_staff_role(array['admin', 'moderator']::public.mort_role[]) then
    return jsonb_build_object('ok', false, 'code', 'content_moderator_required');
  end if;
  -- Production reviews are rating-only and constrained to moderation_status
  -- approved. Rejecting or removing a review would weaken that safety gate.
  if v_action <> 'approve' then
    return jsonb_build_object('ok', false, 'code', 'review_moderation_action_invalid');
  end if;
  if v_reason not in (
    'content_review_completed', 'harassment', 'sexual_content',
    'personal_information', 'threats', 'scam_fraud', 'discrimination',
    'retaliation', 'policy_violation'
  ) then
    return jsonb_build_object('ok', false, 'code', 'review_moderation_reason_code_invalid');
  end if;
  if char_length(btrim(coalesce(p_note, ''))) not between 10 and 1000 then
    return jsonb_build_object('ok', false, 'code', 'review_moderation_note_required');
  end if;

  select * into v_review from public.reviews where id = p_review_id for update;
  if v_review.id is null then
    return jsonb_build_object('ok', false, 'code', 'review_not_found');
  end if;
  if v_review.moderation_status is distinct from 'approved' then
    return jsonb_build_object('ok', false, 'code', 'review_moderation_state_invalid');
  end if;

  insert into public.admin_audit_log (
    actor_id, action, target_type, target_id, reason, metadata
  ) values (
    auth.uid(),
    'reasoned_review_approve',
    'reviews',
    v_review.id::text,
    btrim(p_note),
    jsonb_build_object(
      'previous_status', v_review.moderation_status,
      'new_status', 'approved',
      'reason_code', v_reason
    )
  );

  return jsonb_build_object(
    'ok', true,
    'review_id', v_review.id,
    'status', 'approved',
    'action', v_action
  );
end;
$$;

create or replace function public.get_my_financial_history_v2(
  p_cursor_at timestamptz default null,
  p_cursor_id uuid default null,
  p_year integer default null,
  p_category text default null,
  p_search text default null,
  p_limit integer default 50
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  actor uuid := auth.uid();
  v_limit integer := greatest(1, least(coalesce(p_limit, 50), 50));
  v_category text := lower(nullif(btrim(coalesce(p_category, '')), ''));
  v_search text := lower(nullif(btrim(coalesce(p_search, '')), ''));
begin
  if actor is null then
    raise exception 'authentication_required' using errcode = '42501';
  end if;
  if (p_cursor_at is null) <> (p_cursor_id is null) then
    raise exception 'financial_history_cursor_invalid';
  end if;
  if p_year is not null and (p_year < 2000 or p_year > 2100) then
    raise exception 'financial_history_year_invalid';
  end if;
  if v_search is not null and length(v_search) > 80 then
    raise exception 'financial_history_search_invalid';
  end if;
  if v_category is not null and v_category not in (
    'all','jobs','payments','receipts','earnings','tips','refunds','failed','adjustments','disputed'
  ) then
    raise exception 'financial_history_category_invalid';
  end if;
  if to_regclass('private.stripe_job_payment_attempts') is null
     or to_regclass('private.stripe_job_payment_intents') is null then
    raise exception 'financial_history_unavailable';
  end if;

  return (
    with events as (
      select a.id as event_id,
        'payment_attempt'::text as event_kind,
        'job_funding'::text as event_type,
        'Job funding attempt'::text as title,
        null::text as display_subtitle,
        a.created_at as occurred_at,
        coalesce(p.normalized_state, a.outcome, p.status) as status,
        p.total_amount_cents as amount_cents,
        p.currency_code,
        null::text as receipt_id,
        null::text as order_number,
        true as no_receipt,
        null::text as document_type,
        a.safe_failure_code as safe_code
      from private.stripe_job_payment_attempts a
      join private.stripe_job_payment_intents p on p.id = a.payment_intent_id
      where actor in (p.adult_id, p.teen_id)
      union all
      select l.id,
        'ledger',
        l.event_type,
        case l.event_type
          when 'job_funding_principal' then 'Job funding'
          when 'service_fee' then 'MORT service fee'
          when 'worker_compensation' then 'Job earnings'
          when 'adult_refund' then 'Customer refund'
          when 'tip_principal' then 'Tip'
          when 'transfer' then 'Earnings transfer'
          when 'provider_refund' then 'Provider refund'
          when 'adjustment' then 'Payment adjustment'
          when 'reversal' then 'Payment reversal'
          else 'Payment activity'
        end,
        null::text,
        l.created_at,
        l.direction,
        l.amount_cents,
        l.currency_code,
        null::text,
        null::text,
        true,
        null::text,
        null::text
      from private.stripe_financial_ledger_events l
      join private.stripe_job_payment_intents p on p.id = l.payment_intent_id
      where (p.adult_id = actor and l.event_type in (
          'job_funding_principal','service_fee','adult_refund','provider_refund','adjustment','reversal'
        )) or (p.teen_id = actor and l.event_type in (
          'worker_compensation','tip_principal','transfer','adjustment','reversal'
        ))
      union all
      select t.id,
        'tip',
        'tip',
        case when t.payer_id = actor then 'Tip payment' else 'Tip received' end,
        null::text,
        t.created_at,
        t.normalized_state,
        t.amount_cents,
        t.currency_code,
        null::text,
        null::text,
        true,
        null::text,
        null::text
      from private.stripe_tip_attempts t
      where actor in (t.payer_id, t.worker_id)
      union all
      select d.id,
        'dispute',
        'dispute',
        'Payment dispute',
        null::text,
        d.opened_at,
        d.status,
        d.amount_cents,
        d.currency_code,
        null::text,
        null::text,
        true,
        null::text,
        d.reason_code
      from private.stripe_job_disputes d
      join private.stripe_job_payment_intents p on p.id = d.payment_intent_id
      where actor in (p.adult_id, p.teen_id)
      union all
      select po.id,
        'payout',
        'payout',
        'Stripe payout',
        case when po.destination_last4 is null then po.destination_type
             else coalesce(po.destination_type, 'destination') || ' ending ' || po.destination_last4 end,
        po.created_at,
        po.status,
        po.amount_cents,
        po.currency_code,
        null::text,
        null::text,
        true,
        null::text,
        po.failure_code
      from private.stripe_payout_events po
      join private.stripe_connected_accounts ca on ca.id = po.connected_account_id
      where ca.user_id = actor
    ),
    filtered as (
      select e.* from events e
      where (p_cursor_at is null or (e.occurred_at, e.event_id) < (p_cursor_at, p_cursor_id))
        and (p_year is null or extract(year from e.occurred_at) = p_year)
        and (
          v_category is null or v_category = 'all'
          or (v_category = 'jobs' and e.event_kind in ('payment_attempt','ledger'))
          or (v_category = 'payments' and (e.event_kind = 'payment_attempt'
            or (e.event_kind = 'ledger' and e.event_type in ('job_funding_principal','service_fee'))))
          or (v_category = 'earnings' and (e.event_kind = 'payout'
            or (e.event_kind = 'ledger' and e.event_type in ('worker_compensation','transfer'))))
          or (v_category = 'tips' and e.event_kind = 'tip')
          or (v_category = 'refunds' and e.event_kind = 'ledger' and e.event_type in ('adult_refund','provider_refund'))
          or (v_category = 'failed' and upper(coalesce(e.status,'')) in ('DECLINED','FAILED','CANCELLED','CANCELED','FUNDING_FAILED'))
          or (v_category = 'adjustments' and e.event_kind = 'ledger' and e.event_type in ('adjustment','reversal'))
          or (v_category = 'disputed' and e.event_kind = 'dispute')
        )
        and (v_search is null
          or lower(coalesce(e.title,'')) like '%' || v_search || '%'
          or lower(coalesce(e.display_subtitle,'')) like '%' || v_search || '%'
          or lower(coalesce(e.status,'')) like '%' || v_search || '%')
    ),
    page as (
      select f.*, row_number() over (order by f.occurred_at desc, f.event_id desc) as rn
      from filtered f
      order by f.occurred_at desc, f.event_id desc
      limit v_limit + 1
    ),
    visible as (select * from page where rn <= v_limit)
    select jsonb_build_object(
      'items', coalesce(jsonb_agg(to_jsonb(visible) - 'rn'
        order by visible.occurred_at desc, visible.event_id desc), '[]'::jsonb),
      'next_cursor_at', case when (select count(*) from page) > v_limit
        then (select occurred_at from visible order by rn desc limit 1) else null end,
      'next_cursor_id', case when (select count(*) from page) > v_limit
        then (select event_id from visible order by rn desc limit 1) else null end
    ) from visible
  );
end;
$$;

revoke all on function public.admin_moderate_job(uuid, text, text, text) from public, anon;
revoke all on function public.admin_moderate_review(uuid, text, text, text) from public, anon;
revoke all on function public.get_my_financial_history_v2(timestamptz, uuid, integer, text, text, integer) from public, anon;
grant execute on function public.admin_moderate_job(uuid, text, text, text) to authenticated, service_role;
grant execute on function public.admin_moderate_review(uuid, text, text, text) to authenticated, service_role;
grant execute on function public.get_my_financial_history_v2(timestamptz, uuid, integer, text, text, integer) to authenticated, service_role;
