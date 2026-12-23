-- Keep a distinct applicant-visible message separate from the staff-only reviewer_note.
ALTER TABLE public.verification_cases
  ADD COLUMN IF NOT EXISTS applicant_message text;

DO $migration$
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM pg_constraint
    WHERE conname = 'verification_cases_applicant_message_length_check'
      AND conrelid = 'public.verification_cases'::regclass
  ) THEN
    ALTER TABLE public.verification_cases
      ADD CONSTRAINT verification_cases_applicant_message_length_check
      CHECK (applicant_message IS NULL OR char_length(applicant_message) <= 500);
  END IF;
END
$migration$;

-- Owner-only receipt payload: intentionally excludes evidence_path and reviewer_note.
CREATE OR REPLACE FUNCTION public.list_my_verification_cases_v2()
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
  SELECT coalesce(
    jsonb_agg(
      jsonb_build_object(
        'id', vc.id,
        'verification_type', vc.verification_type,
        'status', vc.status,
        'submitted_at', vc.submitted_at,
        'reviewed_at', vc.reviewed_at,
        'applicant_message', vc.applicant_message
      ) ORDER BY vc.created_at DESC
    ),
    '[]'::jsonb
  )
  FROM public.verification_cases vc
  WHERE vc.user_id = (SELECT auth.uid());
$function$;

-- Wrapper preserves all checks in the existing staff review function and only
-- adds the separate, bounded applicant-facing message after that review succeeds.
CREATE OR REPLACE FUNCTION public.mort_review_verification_case_v2(
  p_case_id uuid,
  p_status public.mort_verification_status,
  p_note text DEFAULT NULL,
  p_expires_at timestamptz DEFAULT NULL,
  p_applicant_message text DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_user uuid := auth.uid();
  v_message text := nullif(btrim(p_applicant_message), '');
  v_case_id uuid;
  v_attestation jsonb;
BEGIN
  IF v_user IS NULL OR NOT private.has_staff_role(ARRAY['admin','moderator']::public.mort_role[]) THEN
    RAISE EXCEPTION 'Authorized verification reviewer required';
  END IF;
  IF p_applicant_message IS NOT NULL AND char_length(p_applicant_message) > 500 THEN
    RAISE EXCEPTION 'Applicant message must be 500 characters or fewer';
  END IF;
  IF p_status = 'rejected'::public.mort_verification_status
     AND (v_message IS NULL OR char_length(v_message) < 3) THEN
    RAISE EXCEPTION 'Applicant guidance must be at least 3 characters when a submission is rejected';
  END IF;

  -- Keep the case-bound document attestation inside the callable RPC boundary.
  -- This records the provider result consumed by the existing guarded review RPC.
  IF p_status = 'verified'::public.mort_verification_status THEN
    v_attestation := public.mort_record_staff_document_review(p_case_id, 'verified', p_note);
    IF coalesce((v_attestation ->> 'ok')::boolean, false) IS NOT TRUE THEN
      RAISE EXCEPTION 'Document review attestation failed: %', coalesce(v_attestation ->> 'code', 'rejected by backend');
    END IF;
  END IF;

  v_case_id := public.mort_review_verification_case(p_case_id, p_status, p_note, p_expires_at);
  UPDATE public.verification_cases
  SET applicant_message = v_message,
      updated_at = now()
  WHERE id = v_case_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Verification case not found after review';
  END IF;
  RETURN v_case_id;
END
$function$;

REVOKE ALL ON FUNCTION public.list_my_verification_cases_v2() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.list_my_verification_cases_v2() TO authenticated;
REVOKE ALL ON FUNCTION public.mort_review_verification_case_v2(uuid, public.mort_verification_status, text, timestamptz, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.mort_review_verification_case_v2(uuid, public.mort_verification_status, text, timestamptz, text) TO authenticated;
