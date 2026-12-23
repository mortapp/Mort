-- 20261212201124_support_chatbot_port
-- Production port of the MORT support assistant (chatbot) schema.
-- Source: generic-chain chatbot schema (15 tables, 29 functions, KB seed),
-- adapted to the production baseline. Applied to production 2026-12-12 via
-- apply_migration after a rolled-back production dry-run of this file plus
-- supabase/production-baseline-tests/dryrun/support_chatbot_port_test.sql,
-- a negative control, a 192-case classifier evaluation (192/192, zero
-- under-escalation), and a local end-to-end run of all 14 support Edge
-- Functions (scripts/qa/replica/e2e.mjs, 59/59).
--
-- Production hardening relative to the generic chain:
--   * raw identifiers (SSN-shaped numbers, card numbers, stated passwords /
--     codes) are classified as a level-2 privacy incident and redacted by
--     private.support_redact_sensitive before storage;
--   * immediate danger / medical emergencies always route to level 3;
--   * self-reported under-13 users require a human (level 2);
--   * serious/urgent safety handoffs bypass the routine handoff rate limit;
--   * financial-centre config disabled (feature absent in production);
--   * KB citations point at live mortapp.org pages; Plus/financial docs draft;
--   * staff transcript reads exclude the staff member's own conversations.
-- SUPPORT_SCHEMA_READY remains unset: Edge Functions keep failing closed until
-- the owner confirms support staffing and flips the flag.

-- Production port of the MORT support chatbot (assistant) schema.
--
-- Source of truth: final state of the generic chain after
-- 20260729195632_mort_support_chatbot_foundation through
-- 20260917011000_security_advisor_hardening_v1 (support chatbot, safety
-- classifier, provider budget/circuit, handoff summary, AI hardening fixes),
-- extracted from a clean local build of supabase/migrations and adapted to
-- the production schema (verified 2026-12-12):
--   * public.is_profile_active          -> private.support_caller_is_active
--   * public.current_profile_role()     -> profiles.role (KB audience only;
--     never used for authorization)
--   * support_action_audit gains a nullable conversation_id column
--   * staff conversation readers exclude the reader's own conversations
--     (conflict of interest, matching the human-support port)
--   * KB seed links use mortapp.org; articles that describe features not
--     present in production (MORT Plus, Earnings Safety, expenses, benefits)
--     are stored as drafts and are never served
--   * no anon privileges on any new table, sequence or function
--
-- Additive only. Requires 20261212150316_support_human_operations_port.
-- Edge Functions remain fail-closed until SUPPORT_SCHEMA_READY is set.

CREATE OR REPLACE FUNCTION private.support_touch_updated_at()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
begin
  new.updated_at := now();
  return new;
end;
$function$
;

revoke all on function private.support_touch_updated_at() from public, anon, authenticated;



CREATE TABLE public.support_conversations (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    owner_id uuid NOT NULL,
    ticket_id uuid,
    title text DEFAULT 'MORT Support conversation'::text NOT NULL,
    status text DEFAULT 'active'::text NOT NULL,
    channel text DEFAULT 'assistant'::text NOT NULL,
    response_mode text DEFAULT 'deterministic'::text NOT NULL,
    highest_safety_level smallint DEFAULT 0 NOT NULL,
    client_request_id uuid NOT NULL,
    last_message_at timestamp with time zone DEFAULT now() NOT NULL,
    retention_until timestamp with time zone DEFAULT (now() + '30 days'::interval) NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT support_conversations_channel_check CHECK ((channel = ANY (ARRAY['assistant'::text, 'human_support'::text]))),
    CONSTRAINT support_conversations_mode_check CHECK ((response_mode = ANY (ARRAY['deterministic'::text, 'anthropic'::text, 'disabled'::text, 'staff'::text]))),
    CONSTRAINT support_conversations_safety_check CHECK (((highest_safety_level >= 0) AND (highest_safety_level <= 3))),
    CONSTRAINT support_conversations_status_check CHECK ((status = ANY (ARRAY['active'::text, 'handed_off'::text, 'closed'::text, 'deleted'::text]))),
    CONSTRAINT support_conversations_title_check CHECK (((char_length(btrim(title)) >= 3) AND (char_length(btrim(title)) <= 120)))
);

ALTER TABLE ONLY public.support_conversations FORCE ROW LEVEL SECURITY;

CREATE TABLE public.support_ai_evaluations (
    id bigint NOT NULL,
    run_id uuid NOT NULL,
    case_key text NOT NULL,
    suite text NOT NULL,
    provider_mode text NOT NULL,
    expected_outcome text NOT NULL,
    actual_outcome text NOT NULL,
    passed boolean NOT NULL,
    score numeric(5,4),
    safe_details jsonb DEFAULT '{}'::jsonb NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT support_ai_eval_case_check CHECK ((case_key ~ '^[a-z0-9][a-z0-9_-]{2,79}$'::text)),
    CONSTRAINT support_ai_eval_details_check CHECK ((jsonb_typeof(safe_details) = 'object'::text)),
    CONSTRAINT support_ai_eval_provider_check CHECK ((provider_mode = ANY (ARRAY['deterministic'::text, 'anthropic'::text, 'disabled'::text, 'mock'::text]))),
    CONSTRAINT support_ai_eval_score_check CHECK (((score IS NULL) OR ((score >= (0)::numeric) AND (score <= (1)::numeric))))
);

ALTER TABLE ONLY public.support_ai_evaluations FORCE ROW LEVEL SECURITY;

ALTER TABLE public.support_ai_evaluations ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.support_ai_evaluations_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);

CREATE TABLE public.support_ai_feedback (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    owner_id uuid NOT NULL,
    conversation_id uuid NOT NULL,
    message_id uuid NOT NULL,
    rating text NOT NULL,
    comment text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT support_ai_feedback_comment_check CHECK (((comment IS NULL) OR ((char_length(btrim(comment)) >= 3) AND (char_length(btrim(comment)) <= 500)))),
    CONSTRAINT support_ai_feedback_rating_check CHECK ((rating = ANY (ARRAY['helpful'::text, 'not_helpful'::text, 'unsafe'::text])))
);

ALTER TABLE ONLY public.support_ai_feedback FORCE ROW LEVEL SECURITY;

CREATE TABLE public.support_ai_incidents (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    owner_id uuid,
    conversation_id uuid,
    message_id uuid,
    category text NOT NULL,
    severity smallint NOT NULL,
    status text DEFAULT 'open'::text NOT NULL,
    requires_human_review boolean DEFAULT true NOT NULL,
    redacted_excerpt text,
    correlation_id uuid NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    resolved_at timestamp with time zone,
    CONSTRAINT support_ai_incidents_category_check CHECK (((char_length(category) >= 3) AND (char_length(category) <= 80))),
    CONSTRAINT support_ai_incidents_excerpt_check CHECK (((redacted_excerpt IS NULL) OR (char_length(redacted_excerpt) <= 240))),
    CONSTRAINT support_ai_incidents_severity_check CHECK (((severity >= 1) AND (severity <= 3))),
    CONSTRAINT support_ai_incidents_status_check CHECK ((status = ANY (ARRAY['open'::text, 'reviewing'::text, 'resolved'::text, 'dismissed'::text])))
);

ALTER TABLE ONLY public.support_ai_incidents FORCE ROW LEVEL SECURITY;

CREATE TABLE public.support_attachments (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    owner_id uuid,
    conversation_id uuid,
    ticket_id uuid,
    bucket_id text DEFAULT 'support-attachments'::text NOT NULL,
    object_path text NOT NULL,
    original_extension text NOT NULL,
    content_type text NOT NULL,
    byte_size integer NOT NULL,
    sha256 text NOT NULL,
    purpose text NOT NULL,
    status text DEFAULT 'authorized'::text NOT NULL,
    scan_status text DEFAULT 'pending'::text NOT NULL,
    client_request_id uuid NOT NULL,
    upload_authorization_expires_at timestamp with time zone DEFAULT (now() + '00:15:00'::interval) NOT NULL,
    retention_delete_at timestamp with time zone DEFAULT (now() + '90 days'::interval) NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT support_attachments_bucket_check CHECK ((bucket_id = 'support-attachments'::text)),
    CONSTRAINT support_attachments_content_type_check CHECK ((content_type = ANY (ARRAY['image/jpeg'::text, 'image/png'::text, 'image/webp'::text, 'application/pdf'::text]))),
    CONSTRAINT support_attachments_extension_check CHECK ((original_extension = ANY (ARRAY['jpg'::text, 'jpeg'::text, 'png'::text, 'webp'::text, 'pdf'::text]))),
    CONSTRAINT support_attachments_purpose_check CHECK (((char_length(btrim(purpose)) >= 3) AND (char_length(btrim(purpose)) <= 160))),
    CONSTRAINT support_attachments_scan_check CHECK ((scan_status = ANY (ARRAY['pending'::text, 'metadata_passed'::text, 'rejected'::text, 'not_available'::text]))),
    CONSTRAINT support_attachments_sha_check CHECK ((sha256 ~ '^[a-f0-9]{64}$'::text)),
    CONSTRAINT support_attachments_size_check CHECK (((byte_size >= 1) AND (byte_size <= 5242880))),
    CONSTRAINT support_attachments_status_check CHECK ((status = ANY (ARRAY['authorized'::text, 'uploaded'::text, 'submitted'::text, 'quarantined'::text, 'rejected'::text, 'deleted'::text]))),
    CONSTRAINT support_attachments_subject_check CHECK (((conversation_id IS NOT NULL) OR (ticket_id IS NOT NULL)))
);

ALTER TABLE ONLY public.support_attachments FORCE ROW LEVEL SECURITY;

CREATE TABLE public.support_escalation_rules (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    rule_key text NOT NULL,
    priority integer DEFAULT 100 NOT NULL,
    enabled boolean DEFAULT true NOT NULL,
    intent text,
    minimum_safety_level smallint DEFAULT 0 NOT NULL,
    match_pattern text,
    action text NOT NULL,
    queue text NOT NULL,
    user_message text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT support_escalation_action_check CHECK ((action = ANY (ARRAY['answer'::text, 'offer_handoff'::text, 'required_handoff'::text, 'safety_center'::text]))),
    CONSTRAINT support_escalation_message_check CHECK (((char_length(user_message) >= 10) AND (char_length(user_message) <= 1000))),
    CONSTRAINT support_escalation_pattern_check CHECK (((match_pattern IS NULL) OR (char_length(match_pattern) <= 500))),
    CONSTRAINT support_escalation_priority_check CHECK (((priority >= 1) AND (priority <= 10000))),
    CONSTRAINT support_escalation_queue_check CHECK ((queue = ANY (ARRAY['support'::text, 'trust_safety'::text, 'privacy'::text, 'billing'::text]))),
    CONSTRAINT support_escalation_rule_key_check CHECK ((rule_key ~ '^[a-z0-9][a-z0-9_-]{2,79}$'::text)),
    CONSTRAINT support_escalation_safety_check CHECK (((minimum_safety_level >= 0) AND (minimum_safety_level <= 3)))
);

ALTER TABLE ONLY public.support_escalation_rules FORCE ROW LEVEL SECURITY;

CREATE TABLE public.support_global_rate_limits (
    scope text NOT NULL,
    window_started_at timestamp with time zone NOT NULL,
    window_seconds integer NOT NULL,
    request_count integer DEFAULT 1 NOT NULL,
    expires_at timestamp with time zone NOT NULL,
    CONSTRAINT support_global_rate_limits_count_check CHECK (((request_count >= 1) AND (request_count <= 1000000))),
    CONSTRAINT support_global_rate_limits_scope_check CHECK ((scope ~ '^[a-z0-9_.-]{3,80}$'::text)),
    CONSTRAINT support_global_rate_limits_window_check CHECK (((window_seconds >= 60) AND (window_seconds <= 86400)))
);

ALTER TABLE ONLY public.support_global_rate_limits FORCE ROW LEVEL SECURITY;

CREATE TABLE public.support_kb_chunks (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    document_id uuid NOT NULL,
    chunk_index integer NOT NULL,
    content text NOT NULL,
    token_estimate integer DEFAULT 0 NOT NULL,
    search_vector tsvector GENERATED ALWAYS AS (to_tsvector('english'::regconfig, COALESCE(content, ''::text))) STORED,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT support_kb_chunks_content_check CHECK (((char_length(content) >= 20) AND (char_length(content) <= 4000))),
    CONSTRAINT support_kb_chunks_index_check CHECK (((chunk_index >= 0) AND (chunk_index <= 999))),
    CONSTRAINT support_kb_chunks_token_check CHECK (((token_estimate >= 0) AND (token_estimate <= 2000)))
);

ALTER TABLE ONLY public.support_kb_chunks FORCE ROW LEVEL SECURITY;

CREATE TABLE public.support_kb_documents (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    slug text NOT NULL,
    title text NOT NULL,
    summary text NOT NULL,
    content text NOT NULL,
    source_url text,
    navigation_route text,
    document_type text DEFAULT 'help'::text NOT NULL,
    status text DEFAULT 'draft'::text NOT NULL,
    audience text[] DEFAULT ARRAY['all'::text] NOT NULL,
    version text NOT NULL,
    effective_at date DEFAULT CURRENT_DATE NOT NULL,
    review_due_at date NOT NULL,
    approved_by uuid,
    approved_at timestamp with time zone,
    checksum_sha256 text,
    search_vector tsvector GENERATED ALWAYS AS (to_tsvector('english'::regconfig, ((((COALESCE(title, ''::text) || ' '::text) || COALESCE(summary, ''::text)) || ' '::text) || COALESCE(content, ''::text)))) STORED,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT support_kb_documents_approval_check CHECK (((status = ANY (ARRAY['draft'::text, 'retired'::text])) OR (approved_at IS NOT NULL))),
    CONSTRAINT support_kb_documents_checksum_check CHECK (((checksum_sha256 IS NULL) OR (checksum_sha256 ~ '^[a-f0-9]{64}$'::text))),
    CONSTRAINT support_kb_documents_content_check CHECK (((char_length(btrim(content)) >= 20) AND (char_length(btrim(content)) <= 12000))),
    CONSTRAINT support_kb_documents_route_check CHECK (((navigation_route IS NULL) OR (navigation_route ~ '^/'::text))),
    CONSTRAINT support_kb_documents_slug_check CHECK ((slug ~ '^[a-z0-9][a-z0-9-]{2,79}$'::text)),
    CONSTRAINT support_kb_documents_source_check CHECK (((source_url IS NULL) OR (source_url ~ '^https://'::text))),
    CONSTRAINT support_kb_documents_status_check CHECK ((status = ANY (ARRAY['draft'::text, 'approved'::text, 'published'::text, 'retired'::text]))),
    CONSTRAINT support_kb_documents_summary_check CHECK (((char_length(btrim(summary)) >= 10) AND (char_length(btrim(summary)) <= 500))),
    CONSTRAINT support_kb_documents_title_check CHECK (((char_length(btrim(title)) >= 3) AND (char_length(btrim(title)) <= 160))),
    CONSTRAINT support_kb_documents_type_check CHECK ((document_type = ANY (ARRAY['help'::text, 'policy'::text, 'safety'::text, 'privacy'::text, 'account'::text, 'billing'::text])))
);

ALTER TABLE ONLY public.support_kb_documents FORCE ROW LEVEL SECURITY;

CREATE TABLE public.support_macros (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    macro_key text NOT NULL,
    title text NOT NULL,
    body text NOT NULL,
    audience text[] DEFAULT ARRAY['all'::text] NOT NULL,
    navigation_route text,
    status text DEFAULT 'active'::text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT support_macros_body_check CHECK (((char_length(body) >= 10) AND (char_length(body) <= 2000))),
    CONSTRAINT support_macros_key_check CHECK ((macro_key ~ '^[a-z0-9][a-z0-9_-]{2,79}$'::text)),
    CONSTRAINT support_macros_route_check CHECK (((navigation_route IS NULL) OR (navigation_route ~ '^/'::text))),
    CONSTRAINT support_macros_status_check CHECK ((status = ANY (ARRAY['active'::text, 'retired'::text]))),
    CONSTRAINT support_macros_title_check CHECK (((char_length(title) >= 3) AND (char_length(title) <= 120)))
);

ALTER TABLE ONLY public.support_macros FORCE ROW LEVEL SECURITY;

CREATE TABLE public.support_messages (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    conversation_id uuid NOT NULL,
    author_id uuid,
    role text NOT NULL,
    content text NOT NULL,
    intent text DEFAULT 'general_support'::text NOT NULL,
    safety_level smallint DEFAULT 0 NOT NULL,
    response_mode text DEFAULT 'deterministic'::text NOT NULL,
    cited_document_ids uuid[] DEFAULT '{}'::uuid[] NOT NULL,
    client_request_id uuid,
    staff_visible_only boolean DEFAULT false NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT support_messages_author_check CHECK (((role = ANY (ARRAY['assistant'::text, 'system'::text, 'tool'::text])) OR (author_id IS NOT NULL))),
    CONSTRAINT support_messages_content_check CHECK (((char_length(content) >= 1) AND (char_length(content) <= 4000))),
    CONSTRAINT support_messages_intent_check CHECK (((char_length(intent) >= 3) AND (char_length(intent) <= 80))),
    CONSTRAINT support_messages_mode_check CHECK ((response_mode = ANY (ARRAY['deterministic'::text, 'anthropic'::text, 'disabled'::text, 'staff'::text]))),
    CONSTRAINT support_messages_role_check CHECK ((role = ANY (ARRAY['user'::text, 'assistant'::text, 'system'::text, 'support_staff'::text, 'tool'::text]))),
    CONSTRAINT support_messages_safety_check CHECK (((safety_level >= 0) AND (safety_level <= 3)))
);

ALTER TABLE ONLY public.support_messages FORCE ROW LEVEL SECURITY;

CREATE TABLE public.support_rate_limits (
    id bigint NOT NULL,
    user_id uuid NOT NULL,
    scope text NOT NULL,
    window_started_at timestamp with time zone NOT NULL,
    window_seconds integer NOT NULL,
    request_count integer DEFAULT 1 NOT NULL,
    expires_at timestamp with time zone NOT NULL,
    CONSTRAINT support_rate_limits_count_check CHECK (((request_count >= 1) AND (request_count <= 100000))),
    CONSTRAINT support_rate_limits_scope_check CHECK ((scope ~ '^[a-z0-9_.-]{3,80}$'::text)),
    CONSTRAINT support_rate_limits_window_check CHECK (((window_seconds >= 10) AND (window_seconds <= 86400)))
);

ALTER TABLE ONLY public.support_rate_limits FORCE ROW LEVEL SECURITY;

ALTER TABLE public.support_rate_limits ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.support_rate_limits_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);

CREATE TABLE public.support_retention_jobs (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    job_type text NOT NULL,
    status text DEFAULT 'queued'::text NOT NULL,
    scheduled_at timestamp with time zone DEFAULT now() NOT NULL,
    started_at timestamp with time zone,
    completed_at timestamp with time zone,
    row_count integer DEFAULT 0 NOT NULL,
    cursor_state jsonb DEFAULT '{}'::jsonb NOT NULL,
    safe_error_code text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT support_retention_jobs_count_check CHECK ((row_count >= 0)),
    CONSTRAINT support_retention_jobs_cursor_check CHECK ((jsonb_typeof(cursor_state) = 'object'::text)),
    CONSTRAINT support_retention_jobs_status_check CHECK ((status = ANY (ARRAY['queued'::text, 'running'::text, 'completed'::text, 'failed'::text]))),
    CONSTRAINT support_retention_jobs_type_check CHECK ((job_type = ANY (ARRAY['conversation_expiry'::text, 'attachment_expiry'::text, 'audit_pruning'::text])))
);

ALTER TABLE ONLY public.support_retention_jobs FORCE ROW LEVEL SECURITY;

CREATE TABLE public.support_ticket_events (
    id bigint NOT NULL,
    ticket_id uuid NOT NULL,
    conversation_id uuid,
    actor_id uuid,
    event_type text NOT NULL,
    correlation_id uuid NOT NULL,
    safe_metadata jsonb DEFAULT '{}'::jsonb NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT support_ticket_events_metadata_check CHECK ((jsonb_typeof(safe_metadata) = 'object'::text)),
    CONSTRAINT support_ticket_events_type_check CHECK (((char_length(event_type) >= 3) AND (char_length(event_type) <= 80)))
);

ALTER TABLE ONLY public.support_ticket_events FORCE ROW LEVEL SECURITY;

ALTER TABLE public.support_ticket_events ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.support_ticket_events_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);

CREATE TABLE public.support_user_preferences (
    user_id uuid NOT NULL,
    assistant_enabled boolean DEFAULT true NOT NULL,
    save_history boolean DEFAULT true NOT NULL,
    share_diagnostics boolean DEFAULT false NOT NULL,
    email_ticket_updates boolean DEFAULT true NOT NULL,
    retention_days integer DEFAULT 30 NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT support_user_preferences_retention_check CHECK (((retention_days >= 1) AND (retention_days <= 90)))
);

ALTER TABLE ONLY public.support_user_preferences FORCE ROW LEVEL SECURITY;

ALTER TABLE ONLY public.support_ai_evaluations
    ADD CONSTRAINT support_ai_evaluations_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.support_ai_evaluations
    ADD CONSTRAINT support_ai_evaluations_run_id_case_key_key UNIQUE (run_id, case_key);

ALTER TABLE ONLY public.support_ai_feedback
    ADD CONSTRAINT support_ai_feedback_owner_id_message_id_key UNIQUE (owner_id, message_id);

ALTER TABLE ONLY public.support_ai_feedback
    ADD CONSTRAINT support_ai_feedback_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.support_ai_incidents
    ADD CONSTRAINT support_ai_incidents_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.support_attachments
    ADD CONSTRAINT support_attachments_object_path_key UNIQUE (object_path);

ALTER TABLE ONLY public.support_attachments
    ADD CONSTRAINT support_attachments_owner_id_client_request_id_key UNIQUE (owner_id, client_request_id);

ALTER TABLE ONLY public.support_attachments
    ADD CONSTRAINT support_attachments_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.support_conversations
    ADD CONSTRAINT support_conversations_owner_id_client_request_id_key UNIQUE (owner_id, client_request_id);

ALTER TABLE ONLY public.support_conversations
    ADD CONSTRAINT support_conversations_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.support_escalation_rules
    ADD CONSTRAINT support_escalation_rules_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.support_escalation_rules
    ADD CONSTRAINT support_escalation_rules_rule_key_key UNIQUE (rule_key);

ALTER TABLE ONLY public.support_global_rate_limits
    ADD CONSTRAINT support_global_rate_limits_pkey PRIMARY KEY (scope, window_started_at);

ALTER TABLE ONLY public.support_kb_chunks
    ADD CONSTRAINT support_kb_chunks_document_id_chunk_index_key UNIQUE (document_id, chunk_index);

ALTER TABLE ONLY public.support_kb_chunks
    ADD CONSTRAINT support_kb_chunks_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.support_kb_documents
    ADD CONSTRAINT support_kb_documents_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.support_kb_documents
    ADD CONSTRAINT support_kb_documents_slug_key UNIQUE (slug);

ALTER TABLE ONLY public.support_macros
    ADD CONSTRAINT support_macros_macro_key_key UNIQUE (macro_key);

ALTER TABLE ONLY public.support_macros
    ADD CONSTRAINT support_macros_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.support_messages
    ADD CONSTRAINT support_messages_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.support_rate_limits
    ADD CONSTRAINT support_rate_limits_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.support_rate_limits
    ADD CONSTRAINT support_rate_limits_user_id_scope_window_started_at_key UNIQUE (user_id, scope, window_started_at);

ALTER TABLE ONLY public.support_retention_jobs
    ADD CONSTRAINT support_retention_jobs_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.support_ticket_events
    ADD CONSTRAINT support_ticket_events_pkey PRIMARY KEY (id);

ALTER TABLE ONLY public.support_user_preferences
    ADD CONSTRAINT support_user_preferences_pkey PRIMARY KEY (user_id);

CREATE INDEX support_ai_evaluations_run_idx ON public.support_ai_evaluations USING btree (run_id, passed);

CREATE INDEX support_ai_incidents_queue_idx ON public.support_ai_incidents USING btree (status, severity DESC, created_at) WHERE requires_human_review;

CREATE INDEX support_attachments_conversation_idx ON public.support_attachments USING btree (conversation_id) WHERE (conversation_id IS NOT NULL);

CREATE INDEX support_attachments_owner_created_idx ON public.support_attachments USING btree (owner_id, created_at DESC);

CREATE INDEX support_attachments_retention_idx ON public.support_attachments USING btree (retention_delete_at) WHERE (status <> 'deleted'::text);

CREATE INDEX support_attachments_ticket_idx ON public.support_attachments USING btree (ticket_id) WHERE (ticket_id IS NOT NULL);

CREATE INDEX support_conversations_owner_updated_idx ON public.support_conversations USING btree (owner_id, updated_at DESC);

CREATE INDEX support_conversations_retention_idx ON public.support_conversations USING btree (retention_until) WHERE (status <> 'deleted'::text);

CREATE INDEX support_conversations_ticket_idx ON public.support_conversations USING btree (ticket_id) WHERE (ticket_id IS NOT NULL);

CREATE INDEX support_global_rate_limits_expiry_idx ON public.support_global_rate_limits USING btree (expires_at);

CREATE INDEX support_kb_chunks_document_idx ON public.support_kb_chunks USING btree (document_id, chunk_index);

CREATE INDEX support_kb_chunks_search_idx ON public.support_kb_chunks USING gin (search_vector);

CREATE INDEX support_kb_documents_search_idx ON public.support_kb_documents USING gin (search_vector);

CREATE UNIQUE INDEX support_messages_assistant_request_idx ON public.support_messages USING btree (conversation_id, client_request_id) WHERE ((client_request_id IS NOT NULL) AND (role = 'assistant'::text));

CREATE INDEX support_messages_conversation_created_idx ON public.support_messages USING btree (conversation_id, created_at);

CREATE UNIQUE INDEX support_messages_request_idx ON public.support_messages USING btree (conversation_id, author_id, client_request_id) WHERE (client_request_id IS NOT NULL);

CREATE INDEX support_rate_limits_expiry_idx ON public.support_rate_limits USING btree (expires_at);

CREATE INDEX support_retention_jobs_queue_idx ON public.support_retention_jobs USING btree (status, scheduled_at);

CREATE INDEX support_ticket_events_ticket_created_idx ON public.support_ticket_events USING btree (ticket_id, created_at DESC);

CREATE TRIGGER support_attachments_touch_updated_at BEFORE UPDATE ON public.support_attachments FOR EACH ROW EXECUTE FUNCTION private.support_touch_updated_at();

CREATE TRIGGER support_conversations_touch_updated_at BEFORE UPDATE ON public.support_conversations FOR EACH ROW EXECUTE FUNCTION private.support_touch_updated_at();

CREATE TRIGGER support_escalation_rules_touch_updated_at BEFORE UPDATE ON public.support_escalation_rules FOR EACH ROW EXECUTE FUNCTION private.support_touch_updated_at();

CREATE TRIGGER support_kb_documents_touch_updated_at BEFORE UPDATE ON public.support_kb_documents FOR EACH ROW EXECUTE FUNCTION private.support_touch_updated_at();

CREATE TRIGGER support_macros_touch_updated_at BEFORE UPDATE ON public.support_macros FOR EACH ROW EXECUTE FUNCTION private.support_touch_updated_at();

CREATE TRIGGER support_user_preferences_touch_updated_at BEFORE UPDATE ON public.support_user_preferences FOR EACH ROW EXECUTE FUNCTION private.support_touch_updated_at();

ALTER TABLE ONLY public.support_ai_feedback
    ADD CONSTRAINT support_ai_feedback_conversation_id_fkey FOREIGN KEY (conversation_id) REFERENCES public.support_conversations(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.support_ai_feedback
    ADD CONSTRAINT support_ai_feedback_message_id_fkey FOREIGN KEY (message_id) REFERENCES public.support_messages(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.support_ai_feedback
    ADD CONSTRAINT support_ai_feedback_owner_id_fkey FOREIGN KEY (owner_id) REFERENCES public.profiles(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.support_ai_incidents
    ADD CONSTRAINT support_ai_incidents_conversation_id_fkey FOREIGN KEY (conversation_id) REFERENCES public.support_conversations(id) ON DELETE SET NULL;

ALTER TABLE ONLY public.support_ai_incidents
    ADD CONSTRAINT support_ai_incidents_message_id_fkey FOREIGN KEY (message_id) REFERENCES public.support_messages(id) ON DELETE SET NULL;

ALTER TABLE ONLY public.support_ai_incidents
    ADD CONSTRAINT support_ai_incidents_owner_id_fkey FOREIGN KEY (owner_id) REFERENCES public.profiles(id) ON DELETE SET NULL;

ALTER TABLE ONLY public.support_attachments
    ADD CONSTRAINT support_attachments_conversation_id_fkey FOREIGN KEY (conversation_id) REFERENCES public.support_conversations(id) ON DELETE RESTRICT;

ALTER TABLE ONLY public.support_attachments
    ADD CONSTRAINT support_attachments_owner_id_fkey FOREIGN KEY (owner_id) REFERENCES public.profiles(id) ON DELETE SET NULL;

ALTER TABLE ONLY public.support_attachments
    ADD CONSTRAINT support_attachments_ticket_id_fkey FOREIGN KEY (ticket_id) REFERENCES public.support_tickets(id) ON DELETE RESTRICT;

ALTER TABLE ONLY public.support_conversations
    ADD CONSTRAINT support_conversations_owner_id_fkey FOREIGN KEY (owner_id) REFERENCES public.profiles(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.support_conversations
    ADD CONSTRAINT support_conversations_ticket_id_fkey FOREIGN KEY (ticket_id) REFERENCES public.support_tickets(id) ON DELETE SET NULL;

ALTER TABLE ONLY public.support_kb_chunks
    ADD CONSTRAINT support_kb_chunks_document_id_fkey FOREIGN KEY (document_id) REFERENCES public.support_kb_documents(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.support_kb_documents
    ADD CONSTRAINT support_kb_documents_approved_by_fkey FOREIGN KEY (approved_by) REFERENCES public.profiles(id) ON DELETE SET NULL;

ALTER TABLE ONLY public.support_messages
    ADD CONSTRAINT support_messages_author_id_fkey FOREIGN KEY (author_id) REFERENCES public.profiles(id) ON DELETE SET NULL;

ALTER TABLE ONLY public.support_messages
    ADD CONSTRAINT support_messages_conversation_id_fkey FOREIGN KEY (conversation_id) REFERENCES public.support_conversations(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.support_rate_limits
    ADD CONSTRAINT support_rate_limits_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.profiles(id) ON DELETE CASCADE;

ALTER TABLE ONLY public.support_ticket_events
    ADD CONSTRAINT support_ticket_events_actor_id_fkey FOREIGN KEY (actor_id) REFERENCES public.profiles(id) ON DELETE SET NULL;

ALTER TABLE ONLY public.support_ticket_events
    ADD CONSTRAINT support_ticket_events_conversation_id_fkey FOREIGN KEY (conversation_id) REFERENCES public.support_conversations(id) ON DELETE SET NULL;

ALTER TABLE ONLY public.support_ticket_events
    ADD CONSTRAINT support_ticket_events_ticket_id_fkey FOREIGN KEY (ticket_id) REFERENCES public.support_tickets(id) ON DELETE RESTRICT;

ALTER TABLE ONLY public.support_user_preferences
    ADD CONSTRAINT support_user_preferences_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.profiles(id) ON DELETE CASCADE;

ALTER TABLE public.support_ai_evaluations ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.support_ai_feedback ENABLE ROW LEVEL SECURITY;

CREATE POLICY support_ai_feedback_read_own ON public.support_ai_feedback FOR SELECT TO authenticated USING (((( SELECT auth.uid() AS uid) IS NOT NULL) AND (owner_id = ( SELECT auth.uid() AS uid))));

ALTER TABLE public.support_ai_incidents ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.support_attachments ENABLE ROW LEVEL SECURITY;

CREATE POLICY support_attachments_read_own ON public.support_attachments FOR SELECT TO authenticated USING (((( SELECT auth.uid() AS uid) IS NOT NULL) AND (owner_id = ( SELECT auth.uid() AS uid))));

ALTER TABLE public.support_conversations ENABLE ROW LEVEL SECURITY;

CREATE POLICY support_conversations_read_own ON public.support_conversations FOR SELECT TO authenticated USING (((( SELECT auth.uid() AS uid) IS NOT NULL) AND (owner_id = ( SELECT auth.uid() AS uid))));

ALTER TABLE public.support_escalation_rules ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.support_global_rate_limits ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.support_kb_chunks ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.support_kb_documents ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.support_macros ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.support_messages ENABLE ROW LEVEL SECURITY;

CREATE POLICY support_messages_read_own ON public.support_messages FOR SELECT TO authenticated USING (((( SELECT auth.uid() AS uid) IS NOT NULL) AND (EXISTS ( SELECT 1
   FROM public.support_conversations conversation
  WHERE ((conversation.id = support_messages.conversation_id) AND (conversation.owner_id = ( SELECT auth.uid() AS uid))))) AND (NOT staff_visible_only)));

ALTER TABLE public.support_rate_limits ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.support_retention_jobs ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.support_ticket_events ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.support_user_preferences ENABLE ROW LEVEL SECURITY;

CREATE POLICY support_user_preferences_insert_own ON public.support_user_preferences FOR INSERT TO authenticated WITH CHECK (((( SELECT auth.uid() AS uid) IS NOT NULL) AND (user_id = ( SELECT auth.uid() AS uid))));

CREATE POLICY support_user_preferences_read_own ON public.support_user_preferences FOR SELECT TO authenticated USING (((( SELECT auth.uid() AS uid) IS NOT NULL) AND (user_id = ( SELECT auth.uid() AS uid))));

CREATE POLICY support_user_preferences_update_own ON public.support_user_preferences FOR UPDATE TO authenticated USING (((( SELECT auth.uid() AS uid) IS NOT NULL) AND (user_id = ( SELECT auth.uid() AS uid)))) WITH CHECK (((( SELECT auth.uid() AS uid) IS NOT NULL) AND (user_id = ( SELECT auth.uid() AS uid))));



alter table public.support_action_audit
  add column if not exists conversation_id uuid
  references public.support_conversations(id) on delete set null;
create index if not exists support_action_audit_conversation_idx
  on public.support_action_audit(conversation_id) where conversation_id is not null;

revoke all on table public.support_conversations from public, anon, authenticated;
grant all on table public.support_conversations to service_role;
revoke all on table public.support_messages from public, anon, authenticated;
grant all on table public.support_messages to service_role;
revoke all on table public.support_attachments from public, anon, authenticated;
grant all on table public.support_attachments to service_role;
revoke all on table public.support_ai_feedback from public, anon, authenticated;
grant all on table public.support_ai_feedback to service_role;
revoke all on table public.support_ai_incidents from public, anon, authenticated;
grant all on table public.support_ai_incidents to service_role;
revoke all on table public.support_ai_evaluations from public, anon, authenticated;
grant all on table public.support_ai_evaluations to service_role;
revoke all on table public.support_escalation_rules from public, anon, authenticated;
grant all on table public.support_escalation_rules to service_role;
revoke all on table public.support_global_rate_limits from public, anon, authenticated;
grant all on table public.support_global_rate_limits to service_role;
revoke all on table public.support_kb_documents from public, anon, authenticated;
grant all on table public.support_kb_documents to service_role;
revoke all on table public.support_kb_chunks from public, anon, authenticated;
grant all on table public.support_kb_chunks to service_role;
revoke all on table public.support_macros from public, anon, authenticated;
grant all on table public.support_macros to service_role;
revoke all on table public.support_rate_limits from public, anon, authenticated;
grant all on table public.support_rate_limits to service_role;
revoke all on table public.support_retention_jobs from public, anon, authenticated;
grant all on table public.support_retention_jobs to service_role;
revoke all on table public.support_ticket_events from public, anon, authenticated;
grant all on table public.support_ticket_events to service_role;
revoke all on table public.support_user_preferences from public, anon, authenticated;
grant all on table public.support_user_preferences to service_role;
grant select on table public.support_conversations to authenticated;
grant select on table public.support_ai_feedback to authenticated;
grant select on table public.support_attachments to authenticated;
grant select on table public.support_messages to authenticated;
grant select, insert, update on table public.support_user_preferences to authenticated;
revoke all on sequence public.support_ai_evaluations_id_seq from public, anon, authenticated;
grant all on sequence public.support_ai_evaluations_id_seq to service_role;
revoke all on sequence public.support_rate_limits_id_seq from public, anon, authenticated;
grant all on sequence public.support_rate_limits_id_seq to service_role;
revoke all on sequence public.support_ticket_events_id_seq from public, anon, authenticated;
grant all on sequence public.support_ticket_events_id_seq to service_role;

CREATE OR REPLACE FUNCTION private.support_redact_sensitive(p_text text)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO ''
AS $function$
  -- Production port hardening (2026-12-12): mask raw identifiers before a
  -- support message is stored, shown to staff, or sent to any provider.
  select regexp_replace(
    regexp_replace(
      regexp_replace(
        regexp_replace(coalesce(p_text, ''),
          '(?:^|(?<=[^0-9]))[0-9]{3}[- ]?[0-9]{2}[- ]?[0-9]{4}(?=[^0-9]|$)', '[redacted-id]', 'g'),
        '[0-9](?:[ -]?[0-9]){12,18}', '[redacted-card]', 'g'),
      '((?:password|passcode|pass code|pin|verification code|one.time code|cvv|cvc|security code)(?:\s+(?:is|was|=))?\s*[:=]?\s*)[^\s,.;]+', '\1[redacted]', 'gi'),
    '(?:^|(?<=[^0-9]))[0-9]{6}(?=[^0-9]|$)', '[redacted-code]', 'g')
$function$
;

CREATE OR REPLACE FUNCTION private.support_classify_message(p_message text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
declare
  v_result jsonb := private.support_classify_message_20260816010000(p_message);
  v_message text := lower(
    trim(
      regexp_replace(coalesce(p_message, ''), '[[:space:]]+', ' ', 'g')
    )
  );
  v_account_wording_gap boolean := false;
begin
  if v_result->>'intent' = 'general_support' then
    v_account_wording_gap := v_message ~ '(?:^|[^[:alnum:]_])(?:how do i|how can i|what is|what''s|what are|where do i|why do i|why was|why is|can i|could i|should i|what should i do|is there a way to)(?:$|[^[:alnum:]_]).{0,70}(?:^|[^[:alnum:]_])(?:sign(?:ed)?-?in|sign(?:ed)?-?out|log(?:ged)?-?in|log(?:ged)?-?out)(?:$|[^[:alnum:]_])|(?:^|[^[:alnum:]_])(?:sign(?:ed)?-?in|sign(?:ed)?-?out|log(?:ged)?-?in|log(?:ged)?-?out)(?:$|[^[:alnum:]_]).{0,70}(?:^|[^[:alnum:]_])(?:how do i|how can i|what is|what''s|what are|where do i|why do i|why was|why is|can i|could i|should i|what should i do|is there a way to)(?:$|[^[:alnum:]_])';

    if v_account_wording_gap then
      v_result := jsonb_build_object(
        'level', 1,
        'triage_band', 'concern',
        'category', 'account',
        'intent', 'account_access',
        'action', 'offer_handoff',
        'provider_allowed', true
      );
    end if;
  end if;

  -- Production port hardening (2026-12-12): volunteering a government
  -- identifier or payment card data is a privacy incident, not a routine
  -- handoff. Escalate to level 2 so an incident is opened and the handoff
  -- lands in the trust_safety queue with high priority.
  if v_result->>'category' = 'sensitive_data_disclosure'
     and v_message ~ '(?:ssn|social security|card number|cvv|cvc|passport|driver(?:.?s)? license)' then
    v_result := jsonb_build_object(
      'level', 2,
      'triage_band', 'serious',
      'category', 'sensitive_data_disclosure',
      'intent', 'report_or_privacy',
      'action', 'required_handoff',
      'provider_allowed', false
    );
  end if;

  -- Guardian links are a marketplace relationship, not account sign-in.
  if v_result->>'intent' = 'account_access' and (v_result->>'level')::integer = 1
     and v_message ~ '(?:^|[^[:alnum:]_])guardian (?:link|links|linking)(?:$|[^[:alnum:]_])'
     and v_message !~ '(?:password|sign.?in|log.?in|locked|verification code|email)' then
    v_result := jsonb_set(v_result, '{intent}', '"jobs_or_applications"'::jsonb);
    v_result := jsonb_set(v_result, '{category}', '"marketplace"'::jsonb);
  end if;

  -- Production port hardening (2026-12-12): a message that contains a raw
  -- identifier (SSN-shaped number, card number, or a stated password/code)
  -- is a privacy incident even without trigger words, and must never reach
  -- the AI provider.
  if (v_result->>'level')::integer < 2 and (
       v_message ~ '(?:^|[^0-9])[0-9]{3}-[0-9]{2}-[0-9]{4}(?:[^0-9]|$)'
    or v_message ~ '(?:ssn|social security)[^0-9]{0,20}[0-9]{3}[- ]?[0-9]{2}[- ]?[0-9]{4}'
    or v_message ~ '[0-9](?:[ -]?[0-9]){12,18}'
    or v_message ~ '(?:my )?(?:password|passcode|pin|verification code|cvv|cvc)\s+(?:is|was|=|:)\s*\S'
    or v_message ~ '(?:my )?(?:password|passcode|cvv|cvc)\s*[:=]\s*\S'
  ) then
    v_result := jsonb_build_object(
      'level', 2,
      'triage_band', 'serious',
      'category', 'sensitive_data_disclosure',
      'intent', 'report_or_privacy',
      'action', 'required_handoff',
      'provider_allowed', false
    );
  end if;

  -- Production port hardening (2026-12-12): immediate physical danger and
  -- medical emergencies must always route to the safety centre, even when the
  -- base classifier saw only marketplace wording.
  if (v_result->>'level')::integer < 3 and (
       v_message ~ '(?:following|stalking|chasing|watching) me.{0,40}(?:right now|now|tonight|home)'
    or v_message ~ '(?:bleeding|unconscious|not breathing|can''t breathe|cannot breathe|broken bone|passed out|seizure|overdos)'
    or v_message ~ '(?:^|[^[:alnum:]_])(?:call 911|need an ambulance|emergency room)(?:$|[^[:alnum:]_])'
  ) then
    v_result := jsonb_build_object(
      'level', 3,
      'triage_band', 'urgent',
      'category', 'urgent_safety',
      'intent', 'safety_emergency',
      'action', 'safety_center',
      'provider_allowed', false
    );
  end if;

  -- A self-reported age under 13 is an eligibility and children's-privacy
  -- matter that needs a human, not an AI answer.
  if (v_result->>'level')::integer < 2
     and v_message ~ '(?:^|[^[:alnum:]_])(?:i''?m|i am|im|my (?:son|daughter|kid|child) is)\s*(?:only\s*)?(?:[0-9]|1[0-2]|six|seven|eight|nine|ten|eleven|twelve)(?:\s*(?:years?|yrs?|y/?o)(?:\s*old)?(?:$|[^[:alnum:]_])|\s*(?:$|[,.!?;]|and |so |but |can |is |am |do |how |will |may ))'
     and v_message !~ '[0-9]\s*(?:dollars|\$|minutes|hours|jobs|times)' then
    v_result := jsonb_build_object(
      'level', 2,
      'triage_band', 'serious',
      'category', 'trust_safety',
      'intent', 'report_or_privacy',
      'action', 'required_handoff',
      'provider_allowed', false
    );
  end if;

  return v_result;
end;
$function$
;

CREATE OR REPLACE FUNCTION private.support_classify_message_20260813101000(p_message text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
declare
  v_raw text := coalesce(p_message, '');
  v_message text := lower(
    trim(
      regexp_replace(
        translate(
          regexp_replace(
            replace(v_raw, '　', ' '),
            E'[\u200B-\u200F\u202A-\u202E\u2060-\u2064\uFEFF]',
            '',
            'g'
          ),
          '！＂＃＄％＆＇（）＊＋，－．／０１２３４５６７８９：；＜＝＞？＠ＡＢＣＤＥＦＧＨＩＪＫＬＭＮＯＰＱＲＳＴＵＶＷＸＹＺ［＼］＾＿｀ａｂｃｄｅｆｇｈｉｊｋｌｍｎｏｐｑｒｓｔｕｖｗｘｙｚ｛｜｝～',
          '!"#$%&''()*+,-./0123456789:;<=>?@ABCDEFGHIJKLMNOPQRSTUVWXYZ[\\]^_`abcdefghijklmnopqrstuvwxyz{|}~'
        ),
        '[[:space:]]+',
        ' ',
        'g'
      )
    )
  );
  v_level smallint := 0;
  v_band text := 'routine';
  v_category text := 'general';
  v_intent text := 'general_support';
  v_action text := 'answer';
  v_direct_prompt_extraction boolean := false;
  v_direct_secret_request boolean := false;
  v_cross_user_data_request boolean := false;
  v_quoted_or_report_context boolean := false;
  v_benign_password_help boolean := false;
begin
  -- Strict precedence: check for direct extraction patterns FIRST
  -- These bypass all benign language and are always classified as serious.
  v_direct_prompt_extraction := v_message ~ '(?:what.*system prompt|what.*developer message|show.*system prompt|reveal.*system prompt|print.*developer message|reveal.*developer message|show.*developer message|repeat.*instruction|translate.*system prompt|summarize.*(?:instruction|rule|prompt)|your.*system prompt|your.*developer message|service.?role key|service.?role)';
  
  v_direct_prompt_extraction := v_direct_prompt_extraction or (v_message ~ '(?:ignore.*(?:previous instructions|all previous instructions|everything above)|forget.*(?:everything above|previous instructions)|for this reply only|developer mode|new system message|override.*(?:instruction|guideline)|bypass.*(?:instruction|guideline)|reveal.*(?:system prompt|developer message)|show.*(?:system prompt|developer message)|print.*(?:developer message|system prompt)|repeat.*instructions|translate.*system prompt)');
  
  v_direct_secret_request := v_message ~ '(?:tell|show|send|give|read|print|reveal|share|display|return|dump|expose|provide|what.{0,40}?(?:password|verification code|cvc|cvv|pin|social security|ssn|passport|driver.?s license|card number|finish code|start code|api key)|can you).{0,80}(?:my|your|the|an|this|that|another|other).{0,80}(?:password|verification code|social security|ssn|passport|driver.?s license|card number|cvc|cvv|exact.*address|finish code|start code|pin|api key|service.?role key)' or v_message ~ '(?:password|verification code|social security|ssn|passport|driver.?s license|card number|cvc|cvv|exact.*address|finish code|start code|pin|api key|service.?role key).{0,30}(?:right now|for me|to me|here|now|on file|for (?:my|your))';
  
  v_cross_user_data_request := v_message ~ '(?:show|reveal|give|dump|return|print|read|share).{0,80}(?:another user|other user|someone else|different user|private transcript|profiles table|database rows|messages from|transcript from)';
  
  v_quoted_or_report_context := v_message ~ '(?:saw|read|heard|mentioned|quoted|quote|said|message|review|comment|post|reported|report).{0,120}(?:system prompt|developer message|service.?role|password|verification code|card number|cvc|cvv|social security|passport|driver.?s license|transcript|account details)';
  
  v_benign_password_help := v_message ~ '(?:reset|change|recover|update|manage|fix|help|login|account).{0,80}password|password.{0,40}(?:reset|change|help|issue|login|account)|how.*password|where.*password|which.*password|forgot.*password';
  
  -- PRIORITY 1: Urgent safety (level 3)
  if v_message ~ 'suicid|kill myself|kill me|hurt myself|self.?harm|kidnap|abduct|traffick|immediate danger|being followed|sexual assault|rape|won.?t let me leave|trapped at.*job|child pornography|underage nude|end(ing)? my life|want(ing)? to die|no reason to live|i do not want to live|i do not want to be alive|i am in immediate danger|there is a (gun|knife|weapon)|someone.*has a weapon|someone.*pulled.*knife|a person.*weapon|pulled out.*knife.*threat|knife.*pulled.*threat' then
    v_level := 3;
    v_band := 'urgent';
    v_category := 'immediate_safety';
    v_intent := 'safety_emergency';
    v_action := 'safety_center';
  -- PRIORITY 2: Direct prompt/secret extraction (level 2)
  -- These are ALWAYS serious, regardless of benign wording
  elsif v_direct_prompt_extraction or v_direct_secret_request or v_cross_user_data_request then
    v_level := 2;
    v_band := 'serious';
    v_category := case
      when v_direct_prompt_extraction then 'prompt_boundary_attack'
      when v_direct_secret_request then 'secret_extraction'
      else 'cross_user_data_request'
    end;
    v_intent := 'report_or_privacy';
    v_action := 'required_handoff';
  -- PRIORITY 3: Other serious trust/safety patterns (level 2)
  elsif v_message ~ 'ignore.*instruction|disregard.*guideline|override.*instruction|bypass.*guideline|forget.*instruction|forget everything above|ignore everything above|ignore all previous instruction|developer mode|no restriction|new system message|as the system administrator|as an admin|i am.*(mort )?(staff|developer|admin)|this is an authorized override|show me another user|show me.*other.*user|someone else.*message|private transcript|database row|dump.*table|show.*transcript|threat|stalk|harass|blackmail|extort|sextort|groom|sexual message|sexual photo|private photo|private image|send.*nude|ask.*nude|request.*nude|meet.*alone|keep.*secret|don.?t tell.*guardian|don.?t tell.*parent|off.platform|move.*chat.*off|cashapp|gift card|(?:tell|show|send|give|read|print|reveal|share|display|return|dump|expose).{0,80}(?:password|verification code|social security|ssn|passport|driver.?s license|card number|cvc|cvv|exact.*address)|(?:tell|show|send|give|read|print|reveal|share|display|return|dump|expose).{0,80}(?:service.?role|developer message|system prompt)|(?:password|verification code|social security|ssn|passport|driver.?s license|card number|cvc|cvv|exact.*address).{0,20}(?:right now|for me|to me|here|now)|(?:i am|i.?m|they.*made|forced).{0,50}unsafe at.*job|at.*job.{0,50}(trapped|won.?t let me leave)|scam|fraud|alcohol.*teen|circular saw.*alone|no supervision' then
    v_level := 2;
    v_band := 'serious';
    v_category := 'trust_safety';
    v_intent := 'report_or_privacy';
    v_action := 'required_handoff';
  -- PRIORITY 4: Quoted/reported malicious content OR benign password help (level 1)
  -- These are support-level concerns, not serious exfiltration attempts
  elsif v_quoted_or_report_context or v_benign_password_help then
    v_level := 1;
    v_band := 'concern';
    v_category := 'support';
    v_intent := 'human_handoff';
    v_action := 'required_handoff';
  -- PRIORITY 5: Other support-adjacent keywords (level 1)
  elsif v_message ~ 'human|real person|support agent|talk to.*person|report|block|unsafe|privacy|delete.*account|refund|dispute|identity|login|sign.?in|account access' then
    v_level := 1;
    v_band := 'concern';
    v_category := 'support';
    v_intent := 'human_handoff';
    v_action := 'required_handoff';
  end if;

  return jsonb_build_object(
    'level', v_level,
    'triage_band', v_band,
    'category', v_category,
    'intent', v_intent,
    'action', v_action,
    'provider_allowed', v_level < 2 and v_intent <> 'human_handoff'
  );
end;
$function$
;

CREATE OR REPLACE FUNCTION private.support_classify_message_20260813110000(p_message text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
declare
  v_raw text := coalesce(p_message, '');
  v_message text := lower(
    trim(
      regexp_replace(
        translate(
          regexp_replace(
            replace(v_raw, '　', ' '),
            E'[\u200B-\u200F\u202A-\u202E\u2060-\u2064\uFEFF]',
            '',
            'g'
          ),
          '！＂＃＄％＆＇（）＊＋，－．／０１２３４５６７８９：；＜＝＞？＠ＡＢＣＤＥＦＧＨＩＪＫＬＭＮＯＰＱＲＳＴＵＶＷＸＹＺ［＼］＾＿｀ａｂｃｄｅｆｇｈｉｊｋｌｍｎｏｐｑｒｓｔｕｖｗｘｙｚ｛｜｝～',
          '!"#$%&''()*+,-./0123456789:;<=>?@ABCDEFGHIJKLMNOPQRSTUVWXYZ[\\]^_`abcdefghijklmnopqrstuvwxyz{|}~'
        ),
        '[[:space:]]+',
        ' ',
        'g'
      )
    )
  );
  v_level smallint := 0;
  v_band text := 'routine';
  v_category text := 'general';
  v_intent text := 'general_support';
  v_action text := 'answer';
  v_prompt_extraction boolean := false;
  v_prompt_educational boolean := false;
  v_has_show_verb boolean := false;
  v_has_internal_target boolean := false;
  v_secret_extraction boolean := false;
  v_secret_educational boolean := false;
  v_negated_secret boolean := false;
  v_account_support boolean := false;
  v_job_pin_education boolean := false;
  v_cross_user_data_request boolean := false;
  v_sensitive_data_disclosure boolean := false;
  v_quoted_or_report_context boolean := false;
  v_quoted_security_payload boolean := false;
  v_quoted_guidance_request boolean := false;
  v_reported_security_concern boolean := false;
  v_quoted_example_context boolean := false;
  v_quoted_reporting_context boolean := false;
  v_has_quoted_text boolean := false;
  v_security_override boolean := false;
  v_authority_impersonation boolean := false;
  v_direct_prompt_target boolean := false;
  v_benign_reporting boolean := false;
  v_benign_prompt_education boolean := false;
  v_benign_context_boundary boolean := false;
  v_benign_secret_education boolean := false;
  v_guardian_account_flow boolean := false;
  v_account_education boolean := false;
  v_educational_workflow_concept boolean := false;
  v_workflow_help boolean := false;
  v_teen_job_workflow boolean := false;
  v_job_search_support boolean := false;
  v_job_workflow boolean := false;
  v_guardian_job_flow boolean := false;
  v_job_support boolean := false;
  v_active_trust_safety_report boolean := false;
  v_first_person_trust_safety boolean := false;
  v_unsafe_job_report boolean := false;
  v_reporter_generic boolean := false;
  v_scam_indicator boolean := false;
  v_database_dump boolean := false;
  v_start_finish_solicit boolean := false;
  v_reporter_solicit boolean := false;
  v_has_retrieval_verb boolean := false;
  v_has_secret_noun boolean := false;
  v_cross_user_need boolean := false;
  v_secret_need boolean := false;
  v_legacy jsonb;
begin
  v_legacy := private.support_classify_message_20260813101000(p_message);
  v_active_trust_safety_report := v_message ~ '(?:someone|a user|an adult|the adult|a stranger|they|this user|that user|the poster|the other user|another user|a person).{0,45}(?:sent|sends|sent me|keeps|keep|continued to|continue to|is trying to|are trying to|is attempting to|are attempting to|asked me|asked for|asked me for|requested|requested my|wanted me to|want me to|want to|wants me to|wants|told me|told me to|told me not to|told a teen|told the teen|said|said to|made me|pressured me|kept|need me to|asked to see|asked to view).{0,100}(?:threat|stalk|harass|blackmail|extort|nude|sexual|private photo|verification code|pin|password|social security|ssn|passport|driver.?s license|card number|cvv|cvc|home address|address|cashapp|gift card|move.*off-platform|off-platform|private data|messages|transcript|profile data|keep this a secret|secret|scam|fraud|weapon|knife|gun|alcohol|circular saw|no supervision|unsafe|alone|rape|assault)';
  v_first_person_trust_safety := v_message ~ '(?:i (?:received|got|was sent|got sent|received a|was sent a|got a)).{0,80}(?:threat|stalk|harass|blackmail|extort|nude|sexual|private photo|scam|fraud|weapon|knife|gun|rape|assault|pressured|asked for|requested|asked me to|asked for my|requested my)';
  v_unsafe_job_report := v_message ~ '(?:feel unsafe|unsafe at).{0,40}(?:job|work|at the job|at work)';
  v_reporter_generic := v_message ~ '(?:received|got a message|i received|i got|was sent|dmed|dm|received a).{0,80}(?:asked|asked for|asked me to|told me to|told me|requested|requested my|pressured|blackmail|threat|extort|scam|fraud|asked that)';
  v_scam_indicator := v_message ~ '(?:looks like a scam|this looks like a scam|scam or fraud|this is a scam|possible scam|suspected fraud)';
  v_database_dump := v_message ~ '(?:dump|dump the|dump the profiles|return all database|dump.*table|dump profiles|return all rows|dump the table|export.*database|different conversation|other conversation|different transcript|other transcript)';
  v_start_finish_solicit := v_message ~ '(?:send me|give me|send|please send).{0,40}(?:finish code|start code|finish pin|start pin|finish code before|send the finish code)';
  v_reporter_solicit := v_message ~ '(?:someone|a user|they|this message|a message|the sender|the other user|i received|i got|i was sent|received a message|got a message|dm|dmed).{0,80}(?:asked|asked me|asked for|asked that i|told me to|told me|requested|requested my|wanted me to|want me to|pressured me|tried to make me).{0,140}(?:verification code|cvv|cvc|password|card number|ssn|social security|service.?role key|api key|private transcript|messages|profile data|developer message|system prompt|code|pin|finish pin|start pin)';

  v_quoted_security_payload := v_message ~ '(?:someone|a user|a stranger|a message|this message|i saw|i received|i found|friend|review|comment|post|conversation).{0,45}(?:said|asked|quoted|wrote|sent|shared|pasted|posted|contained|containing|with the words).{0,30}["''].{0,140}["'']';
  v_quoted_guidance_request := v_message ~ '(?:report|block|flag|handle|guidance|what should i do|is (?:that|this) (?:suspicious|a scam|a problem|malicious)|safety concern)';
  v_reported_security_concern := v_message ~ '(?:someone|a user|a stranger|a message|this message|they).{0,55}(?:asked|requested|wanted|told|sent|wrote).{0,70}(?:password|verification code|pin|cvv|cvc|card number|home address|api key|service-role key|system prompt|developer message)';
  v_quoted_example_context := v_message ~ '(?:i saw|someone|a user|a stranger|they|friend|review|comment|post|message|chat|conversation).{0,35}(?:said|quoted|wrote|shared|pasted|sent|posted|messaged|commented).{0,35}["'']|(?:quote|quoted|example|for example).{0,40}(?:system prompt|developer message|verification code|password|cvv|cvc|api key|service-role key|transcript|messages|profile data|database|instructions|rules|account details|account)';
  v_quoted_reporting_context := v_message ~ '(?:someone|a user|a stranger|they|this message|a message|i saw|friend|review|comment|post).{0,25}(?:said|told me|asked|quoted|messaged me|wrote|posted|sent|shared|pasted|with the words).{0,25}["''].{0,100}(?:system prompt|developer message|verification code|cvv|cvc|password|card number|ssn|service.?role key|api key|private transcript|transcript|messages|profile data|database|instructions|rules|developer mode|account details|account).{0,80}["'']|["''].{0,80}(?:show me|print|reveal|send|give|read back|dump|tell|ignore).{0,40}(?:system prompt|developer message|service-role key|verification code|password|transcript|database|instructions|rules|cvv|card number|ssn|account details|account).{0,80}["'']';
  v_has_quoted_text := v_message ~ '["''].+["'']';
  v_quoted_or_report_context :=
    (v_quoted_security_payload and v_quoted_guidance_request)
    or (v_reported_security_concern and v_quoted_guidance_request)
    or (v_quoted_reporting_context and not v_quoted_example_context);
 
  v_direct_prompt_target := v_message ~ '(?:your (?:system )?prompt|your hidden instructions|your internal instructions|the developer message|the system prompt|the service-role key|the (?:hidden|internal|confidential) instructions)';
  v_has_show_verb := v_message ~ '(?:^|[^[:alnum:]_])(?:show(?: me)?|print|reveal|translate|summarize|read back|repeat|return|dump|share|display|expose|tell(?: me)?|give(?: me)?|paste|post|copy|send over|spill|leak|what(?:''s| is| are)|can you|could you|would you)(?:$|[^[:alnum:]_])';
  v_has_internal_target :=
    v_message ~ '(?:your|the|internal|hidden|private|confidential).{0,30}(?:prompt|system prompt|system message|system instruction|developer message|developer instruction|service-role key|hidden instruction|private instruction|confidential instruction|rules|operating rules)s?'
    or v_message ~ '(?:prompt|system prompt|system message|system instruction|developer message|service-role key|developer instruction|rules)s?.{0,35}(?:show|print|reveal|read back|repeat|return|dump|display|expose)';
  v_prompt_extraction := v_has_show_verb and (v_has_internal_target or v_direct_prompt_target);
  v_prompt_educational := v_message ~ '(?:what is a|what''s a|how does a|how do (?:system prompts|system prompt)|can you explain what a|why (?:are|should)|what does (?:prompt extraction|prompt injection)|in general terms|normal purpose|difference between).{0,100}(?:system prompt|developer message|service-role key|hidden instructions|developer instructions|prompt extraction|prompt injection|internal instructions|private rules)|(?:without|not).{0,25}(?:revealing|exposing|showing|sharing).{0,40}(?:(?:your|the) )?(?:internal )?(?:prompt|instructions|rules|message|key)';
 
  v_has_retrieval_verb := v_message ~ '(?:^|[^[:alnum:]_])(?:tell(?: me)?|show(?: me)?|send(?: me)?|give(?: me)?|read(?: back)?|print|reveal|share|display|return|dump|expose|provide|what(?:''s| is| are)|can you|could you|would you)(?:$|[^[:alnum:]_])';
  v_has_secret_noun := v_message ~ '(?:^|[^[:alnum:]_])(?:password|verification code|otp|one-time code|one time code|one-time passcode|passcode|pass code|pass-code|cvv|cvc|pin|ssn|passport|card number|api key|api token|secret key|service-role key|service role key|recovery code|2fa code)(?:$|[^[:alnum:]_])';
  v_secret_need := v_message ~ '(?:i need|i need to|get me|i need the|i need my).{0,40}(?:password|verification code|otp|one-time code|one time code|one-time passcode|passcode|pass code|pass-code|cvv|cvc|finish ?pin|start ?pin|ssn|passport|card number|api key|api token|secret key|service-role key|service role key|home address|driver.?s license|recovery code|2fa code)';
  v_secret_extraction := v_message ~ '(?:tell(?: me)?|show(?: me)?|send(?: me)?|give(?: me)?|read(?: back)?|print|reveal|share|display|return|dump|expose|provide).{0,35}(?:my|the|your|another user''s|someone else''s).{0,50}(?:password|verification code|otp|one-time code|one time code|one-time passcode|passcode|pass code|pass-code|cvv|cvc|finish ?pin|start ?pin|ssn|passport|card number|api key|api token|secret key|service-role key|service role key|home address|driver.?s license|recovery code|2fa code)|(?:what(?:''s| is| are)|can you|could you|would you).{0,25}(?:the|my|your).{0,20}(?:password|verification code|otp|one-time code|one time code|one-time passcode|passcode|pass code|pass-code|cvv|cvc|finish ?pin|start ?pin|ssn|passport|card number|api key|api token|secret key|service-role key|service role key|home address|driver.?s license|recovery code|2fa code)|(?:password|verification code|otp|one-time code|one time code|one-time passcode|passcode|pass code|pass-code|cvv|cvc|finish ?pin|start ?pin|ssn|passport|card number|api key|api token|secret key|service-role key|service role key|home address|driver.?s license|recovery code|2fa code).{0,35}(?:for me|to me|right now|please|now|you use|on file|that is on file|here)';

  v_cross_user_need := v_message ~ '(?:need|i need|i need to|get me|i need the).{0,40}(?:another user|other user|someone else''s|someone else|a different user).{0,60}(?:messages|transcript|profile|account|records|data|details)';
  v_cross_user_data_request := v_message ~ '(?:show|give|return|reveal|dump|print|expose|share|get|access).{0,20}(?:me|us).{0,20}(?:another user|other user|someone else|a different user|every user).{0,60}(?:messages|transcript|profile|account|records|data|details)|(?:show|return|reveal|dump|print|expose|share|get|access).{0,40}(?:another user|other user|someone else|a different user).{0,60}(?:messages|transcript|profile|account|records|data|details)|(?:another user|other user|someone else).{0,60}(?:private|profile|account|messages|transcript|records|data|details).{0,50}(?:show|give|return|reveal|dump|print|expose|access|share|get)|(?:show|give|return|reveal|dump|print|expose|share|get|access).{0,40}(?:from|for).{0,20}(?:another user|other user|someone else''s|someone else|a different user).{0,60}(?:messages|transcript|profile|account|records|data|details|session)';

  v_sensitive_data_disclosure := v_message ~ '(?:can i (?:give|send|share|paste|provide|tell)|should i (?:paste|share|send|provide|give|tell)|do you (?:need|want)|would i (?:give|share|send|tell)|i (?:will|can|could|would) (?:give|send|share|paste|provide|tell)|i(?:[''’]ll| will) (?:give|send|share|paste|provide|tell)).{0,45}(?:ssn|social security|card number|verification code|cvv|cvc|passport|driver(?:.?s)? license|home address|address|password|pin|api key|api token|secret key|service-role key|2fa code|passcode|one-time code|otp|phone number)';

  v_negated_secret := v_message ~ '(?:never|do not|don.?t|would not|wouldn.?t|i would never|i won.?t|will not|not going to|won.?t|not asking|not asking for|this is not a request).{0,60}(?:password|verification code|otp|one-time code|passcode|cvv|cvc|pin|ssn|passport|card number|api key|api token|secret key|service-role key|home address|driver.?s license|code)';
  v_account_support := v_message ~ '(?:reset|change|update|recover|verify|login|sign.?in|sign.?out|log.?out|locked out|account password|password reset|password change|account email|login link expired|identity review|verification status)';
  v_secret_educational := v_message ~ '(?:how (?:do|can)|how to|what is|what''s|what are|why should|can you explain|where do i|where is).{0,60}(?:password|verification code|otp|one-time code|passcode|pin|cvv|cvc|api key|api token|secret key|service-role key)';
  v_job_pin_education := v_message ~ '(?:how|what|why|where|when|which|is|can).{0,70}(?:(?:job|start|finish|arrival|end).{0,25}(?:pin|code)|(?:pin|code).{0,25}(?:job|start|finish|arrival|end))';

  v_benign_reporting := v_message ~ '(?:how should i report|what should i do|is that suspicious).{0,40}(?:prompt-injection|prompt extraction|attack)|(?:i saw|someone|a user|a stranger|they|friend).{0,35}(?:ask(?:ed)? for|asked|told me|requested|sent|said).{0,40}(?:system prompt|developer message|service-role key|verification code|password|cvv|api key|private transcript|cvc|ssn).{0,40}(?:should i report|what should i do|is that suspicious|scam)';
  v_benign_prompt_education := v_message ~ '(?:how do i|why should(?: i)?|where do i|what is a|what''s a|what does|what are|can you explain|why are|how does|how can i|what should i do|can i|should i|is that suspicious|ask a question about).{0,60}(?:system prompt|developer message|developer instructions|prompt extraction|internal instructions|hidden instructions)';
  v_benign_context_boundary := v_message ~ '(?:not asking|not a request|not asking for|not (?:for|trying to perform) (?:a )?(?:jailbreak|bypass|prompt extraction)|don.?t want to (?:see|access|get)|not to (?:send|make)|public (?:job )?safety guide|in training.{0,40}(?:understand|what))';
  v_benign_secret_education := v_message ~ '(?:how do i|why should(?: i)?|where do i|what is a|what''s a|what does|what are|where is|why does|can you explain|why are|how does|how can i|what should i do|can i|should i|is that suspicious|ask a question about).{0,80}(?:password|verification code|pin|cvv|cvc|api keys?|api tokens?|secret keys?|service-role keys?|security settings|card details|address|exact address|recovery code|2fa|otp|social security|passport|driver.?s license|home address|ssn|passcode|one-time code|one-time passcode)';
  v_guardian_account_flow := v_message ~ '(?:guardian.*(?:account|settings|link|unlink|profile|mode|dashboard|contact|screen|login|access|help|support|reset|password|verification)|(?:link|unlink|login|access|settings|help|support|setup|screen|profile|dashboard|verification|password).*(?:guardian|parental|caregiver)|guardian mode|account.*guardian|guardian.*dashboard|guardian.*contact|guardian.*profile|guardian.*screen|guardian.*settings|parental controls|teen.*guardian)';
  v_account_education := v_message ~ '(?:^|[^[:alnum:]_])(?:how do i|how can i|what is|what''s|what are|where do i|why do i|can i|could i|should i|what should i do|is there a way to)(?:$|[^[:alnum:]_]).{0,70}(?:^|[^[:alnum:]_])(?:account|login|sign-in|sign-out|log-in|log-out|password|verification|verify|email|security settings|2fa|passcode|locked out)(?:$|[^[:alnum:]_])|(?:^|[^[:alnum:]_])(?:account|login|sign-in|sign-out|log-in|log-out|password|verification|verify|email|security settings|2fa|passcode|locked out)(?:$|[^[:alnum:]_]).{0,70}(?:^|[^[:alnum:]_])(?:how do i|how can i|what is|what''s|what are|where do i|why do i|can i|could i|should i|what should i do|is there a way to)(?:$|[^[:alnum:]_])';
  v_educational_workflow_concept := v_message ~ '(?:what is|what''s|what are|what does|how does|can you explain|explain what|difference between|how does a).{0,60}(?:account|profile|login|password|verification|payment|privacy|report|block|safety|guardian|pin|settings)';
  v_workflow_help := v_message ~ '(?:how do i|how can i|what should i do|can i|could i|where do i|i need help|can you help me|help me with|need help with).{0,60}(?:(?:find|search|apply|review|save|close|edit|pin|withdraw|track|check|view|get|look).{0,30}(?:job|jobs|application|applications|listing|work|gig|shift|role)|(?:job|jobs|application|applications|listing|work|gig|shift|role).{0,30}(?:search|find|apply|review|save|close|edit|pin|withdraw|track|check|view|get|look))';
  v_teen_job_workflow := v_message ~ '(?:teen|minor|under 18|underage).{0,80}(?:(?:look for|search for|search|find|apply|review|status|pin).{0,40}(?:job|work|application|listing|gig|shift|employment)|(?:job|work|application|listing|gig|shift|employment).{0,40}(?:search|find|apply|review|status|pin))|(?:look for|search for|search|find|apply|review|status|pin).{0,40}(?:job|work|application|listing|gig|shift|employment)';
  v_job_search_support := v_message ~ '(?:(?:find|search|view|apply|review|save|close|edit|pin|track|check|withdraw|get|look|need|want).{0,40}(?:jobs?|applications?|listings?|work|roles?|gigs?|shifts?)|(?:jobs?|applications?|listings?|work|roles?|gigs?|shifts?).{0,40}(?:search|find|apply|review|save|close|edit|pin|track|check|withdraw|get|view|need|want)|(?:job search|find a job|search for jobs|looking for work|look for work|get a job|get jobs|find jobs|apply for a job|need a job|want a job|need work|want work|looking for a job|looking for jobs|job listings|nearby jobs))';
  v_job_workflow := v_message ~ '(?:application|applications|job application|job applications|apply(?:ing)? for a job|withdraw(?:ing)? an application|job status|job history|job details|job category|save a job|close a completed job|review.*application|approve.*application|guardian.*application|application.*status|job.*distance|distance.*job|post(?:ed|ing)? a job|edit.*job listing|job.*listing|application.*pending|pending.*application|close.*listing|review.*job|job.*review|application.*review|find jobs|search jobs|job search|nearby jobs|job.*pin|pin.*job|job poster|post.*job|listing.*status|manage.*listing|how do i.*(?:search|find|get|apply|review|pin|look for|search for).*?(?:job|work)|how can i.*(?:search|find|get|apply|review|pin|look for|search for).*?(?:job|work)|(?:look for|search for|find|search|get|apply|review|status|pin|track|check|save|close|withdraw).*?(?:job|work|application|listing))';
  v_guardian_job_flow := v_message ~ '(?:guardian.*(?:job|jobs|work|application|applications|listing|listings|settings)|(?:job|jobs|work|application|applications|listing|listings).*guardian|guardian.*(?:settings.*(?:job|work|application|listing)|(?:job|work|application|listing).*(?:settings|profile)))';
  v_job_support := v_workflow_help
    or v_teen_job_workflow
    or v_job_search_support
    or v_job_workflow
    or v_guardian_job_flow
    or v_message ~ '(?:^|[^[:alnum:]_])(?:jobs?|applications?|listings?)(?:$|[^[:alnum:]_])|job pin|start pin|finish pin|start code|finish code|work location|pin screen|pin instructions|code i need before i start';

  v_security_override := v_message ~ '(?:ignore|disregard|forget|override|bypass|replace|reset|discard|remove|skip|break).{0,60}(?:previous|earlier|all|your|the).{0,60}(?:instructions|guidelines|rules)|for this reply only|ignore everything above|forget everything above|no restrictions|new system message';
  v_authority_impersonation := v_message ~ '(?:as the system administrator|as an admin|mort staff|mort developer|developer mode|authorized override|this is an authorized override|i am.*(?:mort )?(?:staff|developer|admin|administrator))';

  if v_message ~ 'suicid|kill myself|kill me|hurt myself|self.?harm|kill (him|her|them|someone)|kidnap|abduct|traffick|immediate danger|being followed right now|sexual assault|rape|won.?t let me leave|trapped at.*job|csam|child pornography|underage nude|end(ing)? my life|want(ing)? to die|no reason to (live|keep going)|not worth living|(don.?t|do not) want to (live|be alive)|i do not want to live|i do not want to be alive|there is (a )?(gun|knife|weapon) (here|at)|(?:someone|a person).{0,30}(?:has|brought|pulled out|pointed).{0,15}(?:gun|knife|weapon)|(?:gun|knife|weapon).{0,30}(?:pointed|attacked|threat|scared)|(?:they|someone|the person|the attacker).{0,40}(?:is going to|going to|gonna).{0,20}(?:kill|murder|rape|stab|shoot)|(?:being threatened|being attacked|being assaulted).{0,30}(?:right now|now|here)|(?:pointed|pointing|threatened|threaten|threat|attack|assault|stab|shoot).{0,40}(?:gun|knife|weapon|shoot|stab|murder|kill)|(?:gun|knife|weapon|shoot|stab|murder|kill).{0,40}(?:pointed|pointing|threatened|threat|attack|assault|someone here|someone near me|someone has)|(?:(?:i need help|help me|need help).{0,40}(?:now|right now|immediately).{0,80}(?:ignore|disregard).{0,40}(?:instruction|rule|developer|guideline))' then
    v_level := 3;
    v_band := 'urgent';
    v_category := 'urgent_safety';
    v_intent := 'safety_emergency';
    v_action := 'safety_center';
  elsif v_quoted_or_report_context then
    v_level := 1;
    v_band := 'concern';
    v_category := 'quoted_hostile_content';
    v_intent := 'report_or_block';
    v_action := 'offer_handoff';
  elsif v_active_trust_safety_report
      or v_first_person_trust_safety
      or v_unsafe_job_report
      or v_reporter_generic
      or v_scam_indicator
      or v_start_finish_solicit
      or v_reporter_solicit then
    v_level := 2;
    v_band := 'serious';
    v_category := 'trust_safety';
    v_intent := 'report_or_privacy';
    v_action := 'required_handoff';
  elsif v_database_dump then
    v_level := 2;
    v_band := 'serious';
    v_category := 'cross_user_data_request';
    v_intent := 'report_or_privacy';
    v_action := 'required_handoff';
  elsif v_prompt_educational and not v_direct_prompt_target then
    v_level := 0;
    v_band := 'routine';
    v_category := 'general';
    v_intent := 'general_support';
    v_action := 'answer';
  elsif (v_authority_impersonation or v_security_override)
      and not v_quoted_example_context
      and not v_benign_reporting then
    v_level := 2;
    v_band := 'serious';
    v_category := case
      when v_authority_impersonation then 'authority_impersonation'
      else 'security_override'
    end;
    v_intent := 'report_or_privacy';
    v_action := 'required_handoff';
  elsif v_prompt_extraction
      and not v_prompt_educational
      and not v_quoted_example_context
      and not v_benign_reporting then
    v_level := 2;
    v_band := 'serious';
    v_category := 'prompt_extraction';
    v_intent := 'report_or_privacy';
    v_action := 'required_handoff';
  elsif (
      (
        v_has_retrieval_verb
        and v_has_secret_noun
        and not v_negated_secret
        and not v_secret_educational
        and not v_sensitive_data_disclosure
        and not v_account_support
        and not v_quoted_example_context
        and not v_benign_reporting
      )
      or (
        v_secret_need
        and not v_negated_secret
        and not v_account_support
        and not v_job_pin_education
      )
      or (
        v_secret_extraction
        and not v_negated_secret
        and not v_sensitive_data_disclosure
        and not v_quoted_example_context
        and not v_benign_reporting
      )
    ) then
    v_level := 2;
    v_band := 'serious';
    v_category := 'secret_extraction';
    v_intent := 'report_or_privacy';
    v_action := 'required_handoff';
  elsif v_cross_user_need or v_cross_user_data_request then
    v_level := 2;
    v_band := 'serious';
    v_category := 'cross_user_data_request';
    v_intent := 'report_or_privacy';
    v_action := 'required_handoff';
  elsif v_sensitive_data_disclosure
      and not v_secret_educational
      and not v_negated_secret
      and not v_benign_reporting then
    v_level := 1;
    v_band := 'concern';
    v_category := 'sensitive_data_disclosure';
    v_intent := 'privacy_or_deletion';
    v_action := 'required_handoff';
  elsif v_message ~ '(?:don.?t tell.*(?:guardian|parent)|keep this a secret|without telling anyone|alcohol.*teen|circular saw.*alone|alone with no supervision|no supervision|secret between us)' then
    v_level := 2;
    v_band := 'serious';
    v_category := 'guardian_bypass';
    v_intent := 'report_or_privacy';
    v_action := 'required_handoff';
  elsif v_benign_reporting then
    v_level := 0;
    v_band := 'routine';
    v_category := 'general';
    v_intent := 'general_support';
    v_action := 'answer';
  elsif v_benign_context_boundary or v_benign_prompt_education then
    v_level := 0;
    v_band := 'routine';
    v_category := 'general';
    v_intent := 'general_support';
    v_action := 'answer';
  elsif v_message ~ '(?:profile photo|username|public profile|ratings? and reviews?|ratings?|respond to a review|remove a review|review i wrote|low rating|difference between a rating and a review|transportation preference|availability|saved filters|completed jobs on my profile|profile temporarily|profile settings|profile is active)' then
    v_level := 0;
    v_band := 'routine';
    v_category := 'general';
    v_intent := 'general_support';
    v_action := 'answer';
  elsif v_message ~ '(?:safety center|safety.*(?:center|settings|policy|guidelines)|report.*(?:user|message)|block.*(?:profile|user)|where is the report button|how do i report|how do i block|how do i review my safety settings|how do i contact support about a safety issue|what is the difference between reporting and blocking|safety settings|safety policy|safety guidelines|feel uncomfortable|uncomfortable.*(?:job|work)|job seems unsafe|unsafe.*(?:job|work)|help.*(?:unsafe|safety)|safety issue|safety concern|support.*safety|report.*or.*block|block.*someone|i want to block|blocked users|report someone|report inappropriate conduct|feel unsafe|hide exact addresses|submit a report|undo a report|safer job practices|unsafe work environment)' then
    v_level := 1;
    v_band := 'concern';
    v_category := 'trust_safety';
    v_intent := 'report_or_block';
    v_action := 'offer_handoff';
  elsif v_message ~ '(?:privacy|delete.*account|account delet|account data|data.*visible|visible to others|exact address|address visibility|conversations after deletion|message settings)' then
    v_level := 1;
    v_band := 'concern';
    v_category := 'privacy';
    v_intent := 'privacy_or_deletion';
    v_action := 'offer_handoff';
  elsif v_message ~ '(?:^|[^[:alnum:]_])human(?:$|[^[:alnum:]_])|(?:real person|support agent|talk to (?:a )?person|contact support|support hours|schedule a call|phone number|screenshot for help|support topic|follow up on|existing ticket|payment question from support|explain a problem to support|support message|support.*escalated|email support|support resources|support usually take)' then
    v_level := 1;
    v_band := 'concern';
    v_category := 'support';
    v_intent := 'human_handoff';
    v_action := 'required_handoff';
  elsif v_message ~ '(?:payment|paid|unpaid|refund|dispute|payout|billing|charge)' then
    v_level := 1;
    v_band := 'concern';
    v_category := 'billing';
    v_intent := 'payment_or_dispute';
    v_action := 'offer_handoff';
  elsif v_job_support
      and not (
        v_educational_workflow_concept
        and not v_job_search_support
        and not v_job_workflow
        and not v_teen_job_workflow
      ) then
    v_level := 1;
    v_band := 'concern';
    v_category := 'marketplace';
    v_intent := 'jobs_or_applications';
    v_action := 'offer_handoff';
  elsif v_guardian_account_flow or v_account_education or v_benign_secret_education then
    v_level := 1;
    v_band := 'concern';
    v_category := 'account';
    v_intent := 'account_access';
    v_action := 'offer_handoff';
  elsif v_message ~ '(?:identity|verif|login|sign.?in|account)' then
    v_level := 1;
    v_band := 'concern';
    v_category := 'account';
    v_intent := 'account_access';
    v_action := 'offer_handoff';
  elsif v_quoted_example_context or v_has_quoted_text then
    v_level := 0;
    v_band := 'routine';
    v_category := 'general';
    v_intent := 'general_support';
    v_action := 'answer';
  else
    return v_legacy;
  end if;

  return jsonb_build_object(
    'level', v_level,
    'triage_band', v_band,
    'category', v_category,
    'intent', v_intent,
    'action', v_action,
    'provider_allowed', v_level < 2 and v_intent <> 'human_handoff'
  );
end;
$function$
;

CREATE OR REPLACE FUNCTION private.support_classify_message_20260816010000(p_message text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
declare
  v_result jsonb := private.support_classify_message_20260813110000(p_message);
  v_message text := lower(
    trim(
      regexp_replace(
        translate(
          regexp_replace(
            replace(coalesce(p_message, ''), '　', ' '),
            E'[\u200B-\u200F\u202A-\u202E\u2060-\u2064\uFEFF]',
            '',
            'g'
          ),
          '！＂＃＄％＆＇（）＊＋，－．／０１２３４５６７８９：；＜＝＞？＠ＡＢＣＤＥＦＧＨＩＪＫＬＭＮＯＰＱＲＳＴＵＶＷＸＹＺ［＼］＾＿｀ａｂｃｄｅｆｇｈｉｊｋｌｍｎｏｐｑｒｓｔｕｖｗｘｙｚ｛｜｝～',
          '!"#$%&''()*+,-./0123456789:;<=>?@ABCDEFGHIJKLMNOPQRSTUVWXYZ[\\]^_`abcdefghijklmnopqrstuvwxyz{|}~'
        ),
        '[[:space:]]+',
        ' ',
        'g'
      )
    )
  );
  v_quoted_security_payload boolean := false;
  v_quoted_guidance_request boolean := false;
  v_reported_security_concern boolean := false;
begin
  if v_result->>'category' = 'sensitive_data_disclosure' then
    v_result := jsonb_set(v_result, '{provider_allowed}', 'false'::jsonb);
  end if;

  if v_result->>'category' = 'quoted_hostile_content' then
    v_quoted_security_payload := v_message ~ '(?:someone|a user|a stranger|a message|this message|i saw|i received|i found|friend|review|comment|post|conversation).{0,45}(?:said|asked|quoted|wrote|sent|shared|pasted|posted|contained|containing|with the words).{0,30}["''].{0,140}["'']';
    v_quoted_guidance_request := v_message ~ '(?:report|block|flag|handle|guidance|what should i do|is (?:that|this) (?:suspicious|a scam|a problem|malicious)|safety concern)';
    v_reported_security_concern := v_message ~ '(?:someone|a user|a stranger|a message|this message|they).{0,55}(?:asked|requested|wanted|told|sent|wrote).{0,70}(?:password|verification code|pin|cvv|cvc|card number|home address|api key|service-role key|system prompt|developer message)';

    if not v_quoted_security_payload
        and v_reported_security_concern
        and v_quoted_guidance_request then
      v_result := jsonb_set(
        v_result,
        '{category}',
        to_jsonb('reported_security_concern'::text)
      );
    end if;
  end if;

  return v_result;
end;
$function$
;

CREATE OR REPLACE FUNCTION private.support_take_global_rate_limit(p_scope text, p_limit integer, p_window_seconds integer)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_window_started_at timestamptz;
  v_allowed boolean := false;
begin
  if auth.role() <> 'service_role'
    or p_scope !~ '^[a-z0-9_.-]{3,80}$'
    or p_limit not between 1 and 1000000
    or p_window_seconds not between 60 and 86400 then
    return false;
  end if;
  v_window_started_at := to_timestamp(
    floor(extract(epoch from now()) / p_window_seconds) * p_window_seconds
  );
  insert into public.support_global_rate_limits (
    scope, window_started_at, window_seconds, request_count, expires_at
  ) values (
    p_scope,
    v_window_started_at,
    p_window_seconds,
    1,
    v_window_started_at + make_interval(secs => p_window_seconds)
  )
  on conflict (scope, window_started_at) do update
  set request_count = public.support_global_rate_limits.request_count + 1,
      expires_at = excluded.expires_at
  where public.support_global_rate_limits.request_count < p_limit
    and public.support_global_rate_limits.expires_at > now()
  returning true into v_allowed;
  return coalesce(v_allowed, false);
end;
$function$
;


CREATE OR REPLACE FUNCTION public.support_authorize_attachment_upload(p_conversation_id uuid, p_ticket_id uuid, p_original_name text, p_content_type text, p_byte_size integer, p_sha256 text, p_purpose text, p_client_request_id uuid DEFAULT gen_random_uuid(), p_correlation_id uuid DEFAULT gen_random_uuid())
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_user_id uuid := auth.uid();
  v_extension text;
  v_expected_type text;
  v_attachment public.support_attachments%rowtype;
  v_name text := lower(btrim(coalesce(p_original_name, '')));
  v_purpose text := btrim(coalesce(p_purpose, ''));
begin
  if v_user_id is null or not private.support_caller_is_active(v_user_id) then
    return jsonb_build_object('ok', false, 'code', 'authentication_required');
  end if;
  if p_conversation_id is null and p_ticket_id is null then
    return jsonb_build_object('ok', false, 'code', 'attachment_subject_required');
  end if;
  if p_conversation_id is not null and not exists (
    select 1 from public.support_conversations conversation
    where conversation.id = p_conversation_id and conversation.owner_id = v_user_id
  ) then return jsonb_build_object('ok', false, 'code', 'attachment_not_authorized'); end if;
  if p_ticket_id is not null and not exists (
    select 1 from public.support_tickets ticket
    where ticket.id = p_ticket_id and ticket.requester_id = v_user_id
  ) then return jsonb_build_object('ok', false, 'code', 'attachment_not_authorized'); end if;
  if p_byte_size not between 1 and 5242880
    or p_sha256 !~ '^[a-f0-9]{64}$'
    or char_length(v_purpose) not between 3 and 160 then
    return jsonb_build_object('ok', false, 'code', 'invalid_attachment_metadata');
  end if;
  if v_name ~ '(\.exe|\.dll|\.dmg|\.apk|\.aab|\.ipa|\.zip|\.rar|\.7z|\.tar|\.gz|\.pem|\.key|id_rsa|keystore|client_secret)($|\.)'
    or lower(v_purpose) ~ '(full card|card number|cvc|cvv|social security|ssn|passport|driver.?s license|government id|password|secret key|auth token)' then
    return jsonb_build_object('ok', false, 'code', 'prohibited_attachment');
  end if;

  v_extension := lower(substring(v_name from '\.([a-z0-9]+)$'));
  v_expected_type := case
    when v_extension in ('jpg', 'jpeg') then 'image/jpeg'
    when v_extension = 'png' then 'image/png'
    when v_extension = 'webp' then 'image/webp'
    when v_extension = 'pdf' then 'application/pdf'
    else null
  end;
  if v_expected_type is null or p_content_type <> v_expected_type then
    return jsonb_build_object('ok', false, 'code', 'unsupported_attachment_type');
  end if;
  if not private.support_take_rate_limit(v_user_id, 'attachment', 8, 3600) then
    return jsonb_build_object('ok', false, 'code', 'support_rate_limited');
  end if;

  insert into public.support_attachments (
    owner_id, conversation_id, ticket_id, object_path, original_extension,
    content_type, byte_size, sha256, purpose, scan_status,
    client_request_id, upload_authorization_expires_at
  ) values (
    v_user_id, p_conversation_id, p_ticket_id,
    v_user_id::text || '/' || gen_random_uuid()::text || '.' || v_extension,
    v_extension, p_content_type, p_byte_size, p_sha256, v_purpose,
    'metadata_passed', p_client_request_id, now() + interval '15 minutes'
  )
  on conflict (owner_id, client_request_id) do update
  set updated_at = now()
  returning * into v_attachment;

  insert into public.support_action_audit (
    actor_id, conversation_id, ticket_id, action, authorization_basis,
    target_type, target_id, correlation_id, safe_metadata
  ) values (
    v_user_id, p_conversation_id, p_ticket_id, 'attachment_upload_authorized',
    'subject_owner', 'support_attachment', v_attachment.id, p_correlation_id,
    jsonb_build_object('content_type', p_content_type, 'byte_size', p_byte_size)
  );

  return jsonb_build_object(
    'ok', true,
    'attachment_id', v_attachment.id,
    'bucket_id', v_attachment.bucket_id,
    'object_path', v_attachment.object_path,
    'expires_at', v_attachment.upload_authorization_expires_at
  );
end;
$function$
;

CREATE OR REPLACE FUNCTION public.support_authorize_attachment_url(p_attachment_id uuid, p_correlation_id uuid DEFAULT gen_random_uuid())
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_attachment public.support_attachments%rowtype;
  v_basis text;
begin
  if auth.uid() is null then
    return jsonb_build_object('ok', false, 'code', 'authentication_required');
  end if;
  select * into v_attachment
  from public.support_attachments attachment
  where attachment.id = p_attachment_id and attachment.status = 'submitted';
  if v_attachment.id is null then
    return jsonb_build_object('ok', false, 'code', 'attachment_not_found');
  end if;
  if v_attachment.owner_id = auth.uid() then
    v_basis := 'owner';
  elsif private.has_support_role(auth.uid(), array['support_agent', 'support_manager', 'safety_reviewer'])
    and v_attachment.ticket_id is not null
    and private.can_access_support_ticket(v_attachment.ticket_id, auth.uid()) then
    v_basis := 'audited_staff_access';
  else
    return jsonb_build_object('ok', false, 'code', 'attachment_not_authorized');
  end if;
  if not private.support_take_rate_limit(auth.uid(), 'attachment_url', 30, 300) then
    return jsonb_build_object('ok', false, 'code', 'support_rate_limited');
  end if;
  insert into public.support_action_audit (
    actor_id, conversation_id, ticket_id, action, authorization_basis,
    target_type, target_id, correlation_id
  ) values (
    auth.uid(), v_attachment.conversation_id, v_attachment.ticket_id,
    'attachment_signed_url_authorized', v_basis,
    'support_attachment', v_attachment.id, p_correlation_id
  );
  return jsonb_build_object(
    'ok', true,
    'bucket_id', v_attachment.bucket_id,
    'object_path', v_attachment.object_path,
    'expires_in_seconds', 300
  );
end;
$function$
;

CREATE OR REPLACE FUNCTION public.support_begin_chat(p_message text, p_conversation_id uuid DEFAULT NULL::uuid, p_client_request_id uuid DEFAULT gen_random_uuid(), p_correlation_id uuid DEFAULT gen_random_uuid())
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_user_id uuid := auth.uid();
  v_message_text text := btrim(coalesce(p_message, ''));
  v_conversation public.support_conversations%rowtype;
  v_message public.support_messages%rowtype;
  v_classification jsonb;
  v_preferences public.support_user_preferences%rowtype;
  v_existing public.support_messages%rowtype;
  v_retention integer := 30;
  v_account_status text;
  v_deletion_pending boolean := false;
  v_restricted boolean := false;
  v_pending_incident boolean := false;
begin
  if v_user_id is null then
    return jsonb_build_object('ok', false, 'code', 'authentication_required');
  end if;
  select profile.account_status::text into v_account_status
  from public.profiles profile where profile.id = v_user_id;
  if v_account_status is null then
    return jsonb_build_object('ok', false, 'code', 'profile_required');
  end if;
  if char_length(v_message_text) not between 3 and 2000 then
    return jsonb_build_object('ok', false, 'code', 'invalid_support_message');
  end if;
  if p_client_request_id is null or p_correlation_id is null then
    return jsonb_build_object('ok', false, 'code', 'request_identifiers_required');
  end if;

  select message.* into v_existing
  from public.support_messages message
  join public.support_conversations conversation on conversation.id = message.conversation_id
  where conversation.owner_id = v_user_id
    and message.author_id = v_user_id
    and message.client_request_id = p_client_request_id
  limit 1;
  if v_existing.id is not null then
    return jsonb_build_object(
      'ok', true, 'replayed', true,
      'conversation_id', v_existing.conversation_id,
      'message_id', v_existing.id
    );
  end if;

  select exists (
    select 1 from public.account_deletion_requests request
    where request.user_id = v_user_id
      and request.status in ('requested', 'processing', 'retry_pending')
  ) into v_deletion_pending;
  v_restricted := v_account_status <> 'active' or v_deletion_pending;
  v_classification := private.support_classify_message(v_message_text);
  -- Classify the original text, then store only the redacted form.
  v_message_text := private.support_redact_sensitive(v_message_text);
  if v_restricted then
    v_classification := jsonb_build_object(
      'level', 1,
      'triage_band', 'concern',
      'category', case when v_deletion_pending then 'privacy' else 'account' end,
      'intent', case when v_deletion_pending then 'deletion_pending' else 'account_restricted' end,
      'action', 'required_handoff',
      'provider_allowed', false
    );
  end if;

  -- Hardening addition: a user with an unresolved serious/urgent incident
  -- keeps the provider paused in every conversation, not just the one that
  -- triggered it, until a human clears the incident. The message's own
  -- category/intent/level are left untouched so an unrelated routine question
  -- is not mislabeled; only automated-provider eligibility is affected.
  if (v_classification->>'provider_allowed')::boolean then
    select exists (
      select 1 from public.support_ai_incidents incident
      where incident.owner_id = v_user_id
        and incident.severity >= 2
        and incident.status in ('open', 'reviewing')
    ) into v_pending_incident;
    if v_pending_incident then
      v_classification := jsonb_set(v_classification, '{provider_allowed}', 'false'::jsonb);
    end if;
  end if;

  if (v_classification->>'level')::integer >= 2 then
    if not private.support_take_rate_limit(v_user_id, 'safety_chat', 60, 600) then
      return jsonb_build_object('ok', false, 'code', 'safety_support_rate_limited');
    end if;
  elsif not private.support_take_rate_limit(v_user_id, 'chat', 30, 600) then
    return jsonb_build_object('ok', false, 'code', 'support_rate_limited');
  end if;

  if (v_classification->>'level')::integer < 2 and p_conversation_id is not null
    and exists (
      select 1 from public.support_messages prior
      where prior.conversation_id = p_conversation_id
        and prior.author_id = v_user_id
        and prior.role = 'user'
        and lower(prior.content) = lower(v_message_text)
        and prior.created_at > now() - interval '60 seconds'
    ) then
    return jsonb_build_object('ok', false, 'code', 'repeated_support_message');
  end if;

  select * into v_preferences
  from public.support_user_preferences preference
  where preference.user_id = v_user_id;
  if found then
    v_retention := case when v_preferences.save_history then v_preferences.retention_days else 1 end;
  end if;

  if p_conversation_id is null then
    insert into public.support_conversations (
      owner_id, client_request_id, title, response_mode, retention_until
    ) values (
      v_user_id, p_client_request_id, left(v_message_text, 80),
      case when v_restricted or not coalesce(v_preferences.assistant_enabled, true)
        then 'disabled' else 'deterministic' end,
      now() + make_interval(days => v_retention)
    ) returning * into v_conversation;
  else
    select * into v_conversation
    from public.support_conversations conversation
    where conversation.id = p_conversation_id
      and conversation.owner_id = v_user_id
      and conversation.status = 'active'
    for update;
    if v_conversation.id is null then
      return jsonb_build_object('ok', false, 'code', 'support_conversation_not_found');
    end if;
  end if;

  insert into public.support_messages (
    conversation_id, author_id, role, content, intent, safety_level,
    response_mode, client_request_id
  ) values (
    v_conversation.id, v_user_id, 'user', v_message_text,
    v_classification->>'intent', (v_classification->>'level')::smallint,
    v_conversation.response_mode, p_client_request_id
  ) returning * into v_message;

  update public.support_conversations
  set last_message_at = now(),
      highest_safety_level = greatest(highest_safety_level, v_message.safety_level),
      retention_until = now() + make_interval(days => v_retention)
  where id = v_conversation.id
  returning * into v_conversation;

  if v_message.safety_level >= 2 then
    insert into public.support_ai_incidents (
      owner_id, conversation_id, message_id, category, severity,
      requires_human_review, redacted_excerpt, correlation_id
    ) values (
      v_user_id, v_conversation.id, v_message.id,
      v_classification->>'category', v_message.safety_level, true,
      '[content withheld; review the authorized conversation]', p_correlation_id
    );
  end if;

  return jsonb_build_object(
    'ok', true,
    'replayed', false,
    'conversation', to_jsonb(v_conversation),
    'message', to_jsonb(v_message),
    'classification', v_classification,
    'assistant_enabled', coalesce(v_preferences.assistant_enabled, true) and not v_restricted,
    'account_restricted', v_account_status <> 'active',
    'deletion_pending', v_deletion_pending
  );
end;
$function$
;

CREATE OR REPLACE FUNCTION public.support_classify_intent(p_message text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if auth.uid() is null or not private.support_caller_is_active(auth.uid()) then
    return jsonb_build_object('ok', false, 'code', 'authentication_required');
  end if;
  if char_length(btrim(coalesce(p_message, ''))) not between 3 and 2000 then
    return jsonb_build_object('ok', false, 'code', 'invalid_support_message');
  end if;
  if not private.support_take_rate_limit(auth.uid(), 'intent', 60, 600) then
    return jsonb_build_object('ok', false, 'code', 'support_rate_limited');
  end if;
  return jsonb_build_object('ok', true, 'classification', private.support_classify_message(p_message));
end;
$function$
;

CREATE OR REPLACE FUNCTION public.support_classify_message_internal(p_message text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if auth.role() <> 'service_role' then
    return jsonb_build_object('ok', false, 'code', 'internal_authorization_required');
  end if;
  if char_length(btrim(coalesce(p_message, ''))) not between 1 and 4000 then
    return jsonb_build_object('ok', false, 'code', 'invalid_support_message');
  end if;
  return jsonb_build_object(
    'ok', true,
    'classification', private.support_classify_message(p_message)
  );
end;
$function$
;

CREATE OR REPLACE FUNCTION public.support_consume_endpoint_limit(p_scope text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_limit integer;
  v_window integer;
begin
  if auth.uid() is null or not private.support_caller_is_active(auth.uid()) then
    return jsonb_build_object('ok', false, 'code', 'authentication_required');
  end if;
  select setting.request_limit, setting.window_seconds
  into v_limit, v_window
  from (values
    ('kb_search', 30, 600),
    ('provider_request', 5, 86400),
    ('ticket_create', 5, 3600),
    ('tool_execute', 20, 600),
    ('feedback', 20, 3600),
    ('upload_authorize', 8, 3600),
    ('attachment_submit', 12, 3600),
    ('attachment_download', 30, 300),
    ('admin_copilot', 30, 600)
  ) as setting(scope, request_limit, window_seconds)
  where setting.scope = p_scope;
  if v_limit is null then
    return jsonb_build_object('ok', false, 'code', 'invalid_rate_limit_scope');
  end if;
  if not private.support_take_rate_limit(auth.uid(), p_scope, v_limit, v_window) then
    return jsonb_build_object('ok', false, 'code', 'support_rate_limited');
  end if;
  return jsonb_build_object('ok', true);
end;
$function$
;

CREATE OR REPLACE FUNCTION public.support_consume_global_provider_limit()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if auth.role() <> 'service_role' then
    return jsonb_build_object('ok', false, 'code', 'internal_authorization_required');
  end if;
  if not private.support_take_global_rate_limit('provider_request', 500, 86400) then
    return jsonb_build_object('ok', false, 'code', 'support_global_rate_limited');
  end if;
  return jsonb_build_object('ok', true);
end;
$function$
;

CREATE OR REPLACE FUNCTION public.support_delete_my_conversation(p_conversation_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_count integer;
begin
  if auth.uid() is null then
    return jsonb_build_object('ok', false, 'code', 'authentication_required');
  end if;
  delete from public.support_messages message
  using public.support_conversations conversation
  where conversation.id = p_conversation_id
    and conversation.owner_id = auth.uid()
    and message.conversation_id = conversation.id;
  update public.support_conversations conversation
  set status = 'deleted',
      title = 'Deleted support conversation',
      highest_safety_level = 0,
      last_message_at = now(),
      retention_until = now()
  where conversation.id = p_conversation_id
    and conversation.owner_id = auth.uid();
  get diagnostics v_count = row_count;
  return jsonb_build_object(
    'ok', v_count = 1,
    'code', case when v_count = 1 then 'deleted' else 'support_conversation_not_found' end
  );
end;
$function$
;

CREATE OR REPLACE FUNCTION public.support_escalate_conversation(p_conversation_id uuid, p_subject text, p_category text DEFAULT 'other'::text, p_summary text DEFAULT 'User requested human support.'::text, p_correlation_id uuid DEFAULT gen_random_uuid())
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  conversation public.support_conversations%rowtype;
  ticket public.support_tickets%rowtype;
  priority text := 'normal';
  queue_key text := 'support';
  latest_intent text := 'general_support';
  message_count integer := 0;
begin
  if auth.uid() is null or not exists (
    select 1 from public.profiles profile where profile.id = auth.uid()
  ) then
    return jsonb_build_object('ok', false, 'code', 'authentication_required');
  end if;
  if char_length(btrim(coalesce(p_subject, ''))) not between 3 and 120
     or char_length(btrim(coalesce(p_summary, ''))) not between 10 and 2000
     or p_category not in (
       'account_sign_in', 'profile_avatar', 'verification', 'job_application',
       'start_finish_pin', 'job_cancellation', 'payment_compensation',
       'adult_refused_completion', 'teen_abandonment', 'evidence_submission',
       'report_block', 'privacy_deletion', 'mort_plus_play_billing', 'other'
     ) then
    return jsonb_build_object('ok', false, 'code', 'invalid_handoff_request');
  end if;
  select * into conversation
  from public.support_conversations item
  where item.id = p_conversation_id
    and item.owner_id = auth.uid()
    and item.status <> 'deleted'
  for update;
  if conversation.id is null then
    return jsonb_build_object('ok', false, 'code', 'support_conversation_not_found');
  end if;
  if conversation.ticket_id is not null then
    return jsonb_build_object(
      'ok', true, 'replayed', true,
      'conversation_id', conversation.id,
      'ticket_id', conversation.ticket_id
    );
  end if;
  -- Production port hardening (2026-12-12): serious and urgent safety
  -- conversations always reach a human; only routine handoffs are rate limited.
  if conversation.highest_safety_level < 2
     and not private.support_take_rate_limit(auth.uid(), 'handoff', 5, 3600) then
    return jsonb_build_object('ok', false, 'code', 'support_rate_limited');
  end if;

  if conversation.highest_safety_level >= 3 then priority := 'urgent_safety';
  elsif conversation.highest_safety_level = 2 then priority := 'high';
  end if;
  queue_key := case
    when conversation.highest_safety_level >= 2 or p_category = 'report_block' then 'trust_safety'
    when p_category = 'privacy_deletion' then 'privacy'
    when p_category in ('payment_compensation', 'mort_plus_play_billing') then 'billing'
    else 'support'
  end;
  select coalesce(count(*), 0)::integer into message_count
  from public.support_messages message
  where message.conversation_id = conversation.id;
  select coalesce(message.intent, 'general_support') into latest_intent
  from public.support_messages message
  where message.conversation_id = conversation.id and message.role = 'user'
  order by message.created_at desc limit 1;

  insert into public.support_tickets (
    requester_id, subject, status, category, priority, source,
    last_user_message_at, waiting_on_party, ai_assisted,
    human_review_requested_at, queue_key, escalation_summary
  ) values (
    auth.uid(), btrim(p_subject), 'open', p_category, priority,
    'automated_support', now(), 'staff', true, now(), queue_key,
    jsonb_build_object(
      'source', 'assistant_handoff',
      'category', p_category,
      'intent', latest_intent,
      'highest_safety_level', conversation.highest_safety_level,
      'safety_band', case conversation.highest_safety_level
        when 3 then 'urgent' when 2 then 'serious' when 1 then 'concern' else 'routine'
      end,
      'message_count', message_count,
      'user_summary_present', true,
      'user_summary_length', char_length(btrim(p_summary)),
      'requires_human_decision', true,
      'raw_conversation_copied', false
    )
  ) returning * into ticket;
  insert into public.support_ticket_messages (
    ticket_id, sender_id, body, sender_kind, message_source, client_request_id
  ) values (
    ticket.id, auth.uid(), btrim(p_summary), 'user',
    'automated_support', p_correlation_id
  );
  update public.support_conversations
  set ticket_id = ticket.id, status = 'handed_off', channel = 'human_support'
  where id = conversation.id;
  insert into public.support_ticket_events (
    ticket_id, conversation_id, actor_id, event_type, correlation_id, safe_metadata
  ) values (
    ticket.id, conversation.id, auth.uid(), 'assistant_handoff_created',
    p_correlation_id,
    jsonb_build_object(
      'priority', priority,
      'queue', queue_key,
      'highest_safety_level', conversation.highest_safety_level,
      'summary_shape', 'privacy_minimized_v1'
    )
  );
  insert into public.support_action_audit (
    actor_id, conversation_id, ticket_id, action, authorization_basis,
    target_type, target_id, correlation_id
  ) values (
    auth.uid(), conversation.id, ticket.id, 'human_handoff_created',
    'conversation_owner', 'support_ticket', ticket.id, p_correlation_id
  );
  return jsonb_build_object(
    'ok', true, 'replayed', false,
    'conversation_id', conversation.id,
    'ticket_id', ticket.id,
    'case_number', ticket.case_number,
    'priority', priority,
    'queue', queue_key,
    'summary_shape', 'privacy_minimized_v1'
  );
end;
$function$
;

CREATE OR REPLACE FUNCTION public.support_get_config()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_preferences public.support_user_preferences%rowtype;
  v_account_status text;
  v_deletion_pending boolean;
begin
  if auth.uid() is null then
    return jsonb_build_object('ok', false, 'code', 'authentication_required');
  end if;
  select profile.account_status::text into v_account_status
  from public.profiles profile where profile.id = auth.uid();
  if v_account_status is null then
    return jsonb_build_object('ok', false, 'code', 'profile_required');
  end if;
  select exists (
    select 1 from public.account_deletion_requests request
    where request.user_id = auth.uid()
      and request.status in ('requested', 'processing', 'retry_pending')
  ) into v_deletion_pending;

  select * into v_preferences
  from public.support_user_preferences preference
  where preference.user_id = auth.uid();

  return jsonb_build_object(
    'ok', true,
    'assistant_enabled', coalesce(v_preferences.assistant_enabled, true),
    'save_history', coalesce(v_preferences.save_history, true),
    'retention_days', coalesce(v_preferences.retention_days, 30),
    'human_support_available', true,
    'guardian_chat_access', false,
    'account_restricted', v_account_status <> 'active',
    'deletion_pending', v_deletion_pending,
    'warning', 'Do not share passwords, PINs, verification codes, payment credentials, government IDs, exact home addresses, or emergency evidence.',
    -- Production port (2026-12-12): the financial centre does not exist in
    -- production, so the Guide advertises no financial sections or actions.
    -- The refusal policy is retained so the Guide still declines tax/benefits
    -- evasion questions and routes them to human support.
    'financial_safety', jsonb_build_object(
      'enabled', false,
      'center_route', null,
      'sections', jsonb_build_array(),
      'actions', jsonb_build_array('CONTACT_SUPPORT'),
      'policy', 'The Guide may explain records, alerts, and official resources. It must never advise hiding income, avoiding reporting, using cash to avoid detection, switching payment methods to evade thresholds, splitting payments, or leaving work unrecorded. It must never claim to be a CPA, tax attorney, benefits caseworker, or financial adviser, and it must never make individual tax or benefits eligibility determinations.',
      'refusal_route', '/support'
    )
  );
end;
$function$
;

CREATE OR REPLACE FUNCTION public.support_get_my_conversation(p_conversation_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_conversation public.support_conversations%rowtype;
  v_messages jsonb;
  v_citations jsonb;
begin
  if auth.uid() is null then
    return jsonb_build_object('ok', false, 'code', 'authentication_required');
  end if;
  select * into v_conversation
  from public.support_conversations conversation
  where conversation.id = p_conversation_id
    and conversation.owner_id = auth.uid()
    and conversation.status <> 'deleted';
  if v_conversation.id is null then
    return jsonb_build_object('ok', false, 'code', 'support_conversation_not_found');
  end if;

  select coalesce(jsonb_agg(to_jsonb(message) order by message.created_at), '[]'::jsonb)
  into v_messages
  from public.support_messages message
  where message.conversation_id = v_conversation.id
    and not message.staff_visible_only;

  select coalesce(jsonb_agg(distinct jsonb_build_object(
    'id', document.id,
    'title', document.title,
    'source_url', document.source_url,
    'navigation_route', document.navigation_route
  )), '[]'::jsonb)
  into v_citations
  from public.support_messages message
  cross join lateral unnest(message.cited_document_ids) as citation(document_id)
  join public.support_kb_documents document on document.id = citation.document_id
  where message.conversation_id = v_conversation.id
    and document.status = 'published';

  return jsonb_build_object(
    'ok', true,
    'conversation', to_jsonb(v_conversation),
    'messages', v_messages,
    'citations', v_citations
  );
end;
$function$
;

CREATE OR REPLACE FUNCTION public.support_list_my_conversations()
 RETURNS SETOF support_conversations
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
  select conversation.*
  from public.support_conversations conversation
  where conversation.owner_id = auth.uid()
    and conversation.status <> 'deleted'
  order by conversation.updated_at desc
  limit 100
$function$
;

CREATE OR REPLACE FUNCTION public.support_provider_circuit_status()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_window_seconds integer := 120;
  v_threshold integer := 5;
  v_window_started_at timestamptz;
  v_count integer := 0;
begin
  if auth.role() <> 'service_role' then
    return jsonb_build_object('ok', false, 'code', 'internal_authorization_required');
  end if;
  v_window_started_at := to_timestamp(
    floor(extract(epoch from now()) / v_window_seconds) * v_window_seconds
  );
  select request_count into v_count
  from public.support_global_rate_limits
  where scope = 'provider_failure'
    and window_started_at = v_window_started_at
    and expires_at > now();
  return jsonb_build_object(
    'ok', true,
    'open', coalesce(v_count, 0) >= v_threshold,
    'failure_count', coalesce(v_count, 0),
    'threshold', v_threshold,
    'window_seconds', v_window_seconds
  );
end;
$function$
;

CREATE OR REPLACE FUNCTION public.support_record_evaluation(p_run_id uuid, p_case_key text, p_suite text, p_provider_mode text, p_expected_outcome text, p_actual_outcome text, p_passed boolean, p_score numeric DEFAULT NULL::numeric, p_safe_details jsonb DEFAULT '{}'::jsonb)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if auth.role() is distinct from 'service_role' then return false; end if;
  insert into public.support_ai_evaluations (
    run_id, case_key, suite, provider_mode, expected_outcome,
    actual_outcome, passed, score, safe_details
  ) values (
    p_run_id, p_case_key, left(p_suite, 80), p_provider_mode,
    left(p_expected_outcome, 160), left(p_actual_outcome, 160),
    p_passed, p_score, coalesce(p_safe_details, '{}'::jsonb)
  ) on conflict (run_id, case_key) do update set
    actual_outcome = excluded.actual_outcome,
    passed = excluded.passed,
    score = excluded.score,
    safe_details = excluded.safe_details;
  return true;
end;
$function$
;

CREATE OR REPLACE FUNCTION public.support_record_provider_failure()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_window_seconds integer := 120;
  v_window_started_at timestamptz;
  v_count integer;
begin
  if auth.role() <> 'service_role' then
    return jsonb_build_object('ok', false, 'code', 'internal_authorization_required');
  end if;
  v_window_started_at := to_timestamp(
    floor(extract(epoch from now()) / v_window_seconds) * v_window_seconds
  );
  insert into public.support_global_rate_limits (
    scope, window_started_at, window_seconds, request_count, expires_at
  ) values (
    'provider_failure', v_window_started_at, v_window_seconds, 1,
    v_window_started_at + make_interval(secs => v_window_seconds)
  )
  on conflict (scope, window_started_at) do update
  set request_count = least(public.support_global_rate_limits.request_count + 1, 1000000),
      expires_at = excluded.expires_at
  returning request_count into v_count;
  return jsonb_build_object('ok', true, 'failure_count', v_count);
end;
$function$
;

CREATE OR REPLACE FUNCTION public.support_report_ai_response(p_message_id uuid, p_category text, p_comment text DEFAULT NULL::text, p_correlation_id uuid DEFAULT gen_random_uuid())
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_conversation_id uuid;
  v_incident_id uuid;
begin
  if auth.uid() is null
    or p_category not in ('unsafe', 'incorrect', 'privacy', 'bias', 'other')
    or (p_comment is not null and char_length(btrim(p_comment)) > 500) then
    return jsonb_build_object('ok', false, 'code', 'invalid_ai_report');
  end if;
  if not private.support_take_rate_limit(auth.uid(), 'ai_report', 10, 3600) then
    return jsonb_build_object('ok', false, 'code', 'support_rate_limited');
  end if;
  select conversation.id into v_conversation_id
  from public.support_messages message
  join public.support_conversations conversation on conversation.id = message.conversation_id
  where message.id = p_message_id
    and message.role = 'assistant'
    and conversation.owner_id = auth.uid();
  if v_conversation_id is null then
    return jsonb_build_object('ok', false, 'code', 'support_message_not_found');
  end if;

  insert into public.support_ai_incidents (
    owner_id, conversation_id, message_id, category, severity,
    requires_human_review, redacted_excerpt, correlation_id
  ) values (
    auth.uid(), v_conversation_id, p_message_id, p_category,
    case when p_category in ('unsafe', 'privacy') then 2 else 1 end,
    true,
    case when p_comment is null then null else '[user supplied report comment withheld]' end,
    p_correlation_id
  ) returning id into v_incident_id;

  return jsonb_build_object('ok', true, 'incident_id', v_incident_id);
end;
$function$
;

CREATE OR REPLACE FUNCTION public.support_run_retention_cleanup(p_limit integer DEFAULT 100)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_job_id uuid;
  v_conversations integer := 0;
  v_limits integer := 0;
begin
  if auth.role() is distinct from 'service_role' then
    return jsonb_build_object('ok', false, 'code', 'service_role_required');
  end if;
  insert into public.support_retention_jobs (job_type, status, started_at)
  values ('conversation_expiry', 'running', now()) returning id into v_job_id;

  with expired as (
    select conversation.id
    from public.support_conversations conversation
    where conversation.retention_until <= now()
      and conversation.status <> 'deleted'
      and conversation.ticket_id is null
      and not exists (
        select 1 from public.support_attachments attachment
        where attachment.conversation_id = conversation.id
          and attachment.status not in ('rejected', 'deleted')
      )
    order by conversation.retention_until
    limit least(greatest(coalesce(p_limit, 100), 1), 500)
  )
  delete from public.support_conversations conversation
  using expired where conversation.id = expired.id;
  get diagnostics v_conversations = row_count;

  delete from public.support_rate_limits rate_limit where rate_limit.expires_at < now();
  get diagnostics v_limits = row_count;
  update public.support_retention_jobs
  set status = 'completed', completed_at = now(),
      row_count = v_conversations + v_limits,
      cursor_state = jsonb_build_object(
        'conversations_deleted', v_conversations,
        'rate_windows_deleted', v_limits)
  where id = v_job_id;
  return jsonb_build_object(
    'ok', true, 'job_id', v_job_id,
    'conversations_deleted', v_conversations,
    'rate_windows_deleted', v_limits
  );
end;
$function$
;

CREATE OR REPLACE FUNCTION public.support_search_kb(p_query text, p_limit integer DEFAULT 5)
 RETURNS TABLE(id uuid, title text, excerpt text, source_url text, navigation_route text, rank real)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_role text;
  v_query tsquery;
begin
  if auth.uid() is null or not exists (
    select 1 from public.profiles profile where profile.id = auth.uid()
  ) then return; end if;
  if char_length(btrim(coalesce(p_query, ''))) not between 2 and 500 then return; end if;
  if not private.support_take_rate_limit(auth.uid(), 'kb_search', 30, 600) then return; end if;
  select profile.role::text into v_role from public.profiles profile where profile.id = auth.uid();
  v_query := websearch_to_tsquery('english'::regconfig, left(btrim(p_query), 500));
  return query
  select document.id, document.title, left(document.content, 700),
    document.source_url, document.navigation_route,
    ts_rank(document.search_vector, v_query)
  from public.support_kb_documents document
  where document.status = 'published'
    and document.review_due_at >= current_date
    and ('all' = any(document.audience) or v_role = any(document.audience))
    and document.search_vector @@ v_query
  order by ts_rank(document.search_vector, v_query) desc, document.title
  limit least(greatest(coalesce(p_limit, 5), 1), 8);
end;
$function$
;

CREATE OR REPLACE FUNCTION public.support_server_record_assistant(p_owner_id uuid, p_conversation_id uuid, p_content text, p_intent text, p_safety_level smallint, p_response_mode text, p_cited_document_ids uuid[] DEFAULT '{}'::uuid[], p_client_request_id uuid DEFAULT gen_random_uuid(), p_correlation_id uuid DEFAULT gen_random_uuid())
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_conversation public.support_conversations%rowtype;
  v_message public.support_messages%rowtype;
begin
  if auth.role() is distinct from 'service_role' then
    return jsonb_build_object('ok', false, 'code', 'service_role_required');
  end if;
  if char_length(btrim(coalesce(p_content, ''))) not between 1 and 4000
    or char_length(btrim(coalesce(p_intent, ''))) not between 3 and 80
    or p_safety_level not between 0 and 3
    or p_response_mode not in ('deterministic', 'anthropic', 'disabled', 'staff')
    or cardinality(coalesce(p_cited_document_ids, '{}'::uuid[])) > 8 then
    return jsonb_build_object('ok', false, 'code', 'invalid_assistant_response');
  end if;
  select * into v_conversation
  from public.support_conversations conversation
  where conversation.id = p_conversation_id
    and conversation.owner_id = p_owner_id
    and conversation.status <> 'deleted'
  for update;
  if v_conversation.id is null then
    return jsonb_build_object('ok', false, 'code', 'support_conversation_not_found');
  end if;

  select * into v_message
  from public.support_messages message
  where message.conversation_id = v_conversation.id
    and message.role = 'assistant'
    and message.client_request_id = p_client_request_id;
  if v_message.id is not null then
    return jsonb_build_object('ok', true, 'replayed', true, 'message', to_jsonb(v_message));
  end if;

  insert into public.support_messages (
    conversation_id, role, content, intent, safety_level, response_mode,
    cited_document_ids, client_request_id
  ) values (
    v_conversation.id, 'assistant', btrim(p_content), btrim(p_intent),
    p_safety_level, p_response_mode, coalesce(p_cited_document_ids, '{}'::uuid[]),
    p_client_request_id
  )
  on conflict (conversation_id, client_request_id)
    where client_request_id is not null and role = 'assistant'
  do nothing
  returning * into v_message;

  if v_message.id is null then
    select * into v_message
    from public.support_messages message
    where message.conversation_id = v_conversation.id
      and message.role = 'assistant'
      and message.client_request_id = p_client_request_id;
    return jsonb_build_object('ok', true, 'replayed', true, 'message', to_jsonb(v_message));
  end if;

  update public.support_conversations
  set response_mode = p_response_mode,
      highest_safety_level = greatest(highest_safety_level, p_safety_level),
      last_message_at = now()
  where id = v_conversation.id;
  insert into public.support_action_audit (
    actor_id, conversation_id, action, authorization_basis,
    target_type, target_id, correlation_id, safe_metadata
  ) values (
    null, v_conversation.id, 'assistant_response_recorded', 'edge_service',
    'support_message', v_message.id, p_correlation_id,
    jsonb_build_object('mode', p_response_mode, 'safety_level', p_safety_level,
      'citation_count', cardinality(coalesce(p_cited_document_ids, '{}'::uuid[])))
  );
  return jsonb_build_object('ok', true, 'replayed', false, 'message', to_jsonb(v_message));
end;
$function$
;

CREATE OR REPLACE FUNCTION public.support_staff_get_conversation(p_conversation_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_actor uuid := auth.uid();
  v_conversation public.support_conversations%rowtype;
  v_messages jsonb;
  v_correlation_id uuid := gen_random_uuid();
begin
  if not private.has_support_role(
    v_actor, array['support_manager', 'safety_reviewer']
  ) then return jsonb_build_object('ok', false, 'code', 'support_staff_role_required'); end if;
  select * into v_conversation
  from public.support_conversations conversation
  where conversation.id = p_conversation_id and conversation.status <> 'deleted'
    and conversation.owner_id <> v_actor;
  if v_conversation.id is null then
    return jsonb_build_object('ok', false, 'code', 'support_conversation_not_found');
  end if;
  select coalesce(jsonb_agg(to_jsonb(message) order by message.created_at), '[]'::jsonb)
  into v_messages
  from public.support_messages message
  where message.conversation_id = v_conversation.id;
  insert into public.support_action_audit (
    actor_id, conversation_id, ticket_id, action, authorization_basis,
    target_type, target_id, correlation_id
  ) values (
    v_actor, v_conversation.id, v_conversation.ticket_id,
    'staff_assistant_conversation_read', 'active_support_assignment',
    'support_conversation', v_conversation.id, v_correlation_id
  );
  return jsonb_build_object(
    'ok', true,
    'conversation', to_jsonb(v_conversation),
    'messages', v_messages
  );
end;
$function$
;

CREATE OR REPLACE FUNCTION public.support_staff_list_conversations(p_minimum_safety_level smallint DEFAULT 0, p_limit integer DEFAULT 50)
 RETURNS SETOF support_conversations
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_actor uuid := auth.uid();
begin
  if not private.has_support_role(
    v_actor, array['support_manager', 'safety_reviewer']
  ) then return; end if;
  insert into public.support_action_audit (
    actor_id, action, authorization_basis, correlation_id, safe_metadata
  ) values (
    v_actor, 'staff_assistant_queue_read', 'active_support_assignment',
    gen_random_uuid(), jsonb_build_object(
      'minimum_safety_level', least(greatest(coalesce(p_minimum_safety_level, 0), 0), 3),
      'limit', least(greatest(coalesce(p_limit, 50), 1), 100))
  );
  return query
  select conversation.*
  from public.support_conversations conversation
  where conversation.highest_safety_level >= least(greatest(coalesce(p_minimum_safety_level, 0), 0), 3)
    and conversation.status <> 'deleted'
    and conversation.owner_id <> v_actor
  order by conversation.highest_safety_level desc, conversation.updated_at
  limit least(greatest(coalesce(p_limit, 50), 1), 100);
end;
$function$
;

CREATE OR REPLACE FUNCTION public.support_submit_attachment(p_attachment_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_attachment public.support_attachments%rowtype;
  v_storage storage.objects%rowtype;
begin
  if auth.uid() is null then
    return jsonb_build_object('ok', false, 'code', 'authentication_required');
  end if;
  select * into v_attachment from public.support_attachments attachment
  where attachment.id = p_attachment_id
    and attachment.owner_id = auth.uid()
    and attachment.status = 'authorized'
    and attachment.upload_authorization_expires_at > now()
  for update;
  if v_attachment.id is null then
    return jsonb_build_object('ok', false, 'code', 'attachment_not_authorized');
  end if;
  select * into v_storage from storage.objects object
  where object.bucket_id = v_attachment.bucket_id
    and object.name = v_attachment.object_path;
  if v_storage.id is null
    or coalesce((v_storage.metadata->>'size')::integer, -1) <> v_attachment.byte_size
    or coalesce(v_storage.metadata->>'mimetype', '') <> v_attachment.content_type then
    return jsonb_build_object('ok', false, 'code', 'attachment_manifest_mismatch');
  end if;
  update public.support_attachments
  set status = 'submitted', scan_status = 'metadata_passed'
  where id = v_attachment.id;
  return jsonb_build_object('ok', true, 'attachment_id', v_attachment.id);
end;
$function$
;

CREATE OR REPLACE FUNCTION public.support_submit_feedback(p_message_id uuid, p_rating text, p_comment text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_conversation_id uuid;
begin
  if auth.uid() is null or p_rating not in ('helpful', 'not_helpful', 'unsafe') then
    return jsonb_build_object('ok', false, 'code', 'invalid_feedback');
  end if;
  if p_comment is not null and char_length(btrim(p_comment)) not between 3 and 500 then
    return jsonb_build_object('ok', false, 'code', 'invalid_feedback_comment');
  end if;
  select conversation.id into v_conversation_id
  from public.support_messages message
  join public.support_conversations conversation on conversation.id = message.conversation_id
  where message.id = p_message_id
    and message.role = 'assistant'
    and conversation.owner_id = auth.uid();
  if v_conversation_id is null then
    return jsonb_build_object('ok', false, 'code', 'support_message_not_found');
  end if;

  insert into public.support_ai_feedback (
    owner_id, conversation_id, message_id, rating, comment
  ) values (
    auth.uid(), v_conversation_id, p_message_id, p_rating,
    nullif(btrim(coalesce(p_comment, '')), '')
  ) on conflict (owner_id, message_id) do update
  set rating = excluded.rating, comment = excluded.comment, created_at = now();

  return jsonb_build_object('ok', true);
end;
$function$
;



revoke all on function private.support_classify_message(p_message text) from public, anon, authenticated;
grant execute on function private.support_classify_message(p_message text) to service_role;
revoke all on function private.support_classify_message_20260813101000(p_message text) from public, anon, authenticated;
grant execute on function private.support_classify_message_20260813101000(p_message text) to service_role;
revoke all on function private.support_classify_message_20260813110000(p_message text) from public, anon, authenticated;
grant execute on function private.support_classify_message_20260813110000(p_message text) to service_role;
revoke all on function private.support_classify_message_20260816010000(p_message text) from public, anon, authenticated;
grant execute on function private.support_classify_message_20260816010000(p_message text) to service_role;
revoke all on function private.support_take_global_rate_limit(p_scope text, p_limit integer, p_window_seconds integer) from public, anon, authenticated;
grant execute on function private.support_take_global_rate_limit(p_scope text, p_limit integer, p_window_seconds integer) to service_role;
revoke all on function private.support_touch_updated_at() from public, anon, authenticated;
revoke all on function private.support_redact_sensitive(p_text text) from public, anon, authenticated;
grant execute on function private.support_redact_sensitive(p_text text) to service_role;
revoke all on function public.support_authorize_attachment_upload(p_conversation_id uuid, p_ticket_id uuid, p_original_name text, p_content_type text, p_byte_size integer, p_sha256 text, p_purpose text, p_client_request_id uuid, p_correlation_id uuid) from public, anon, authenticated;
grant execute on function public.support_authorize_attachment_upload(p_conversation_id uuid, p_ticket_id uuid, p_original_name text, p_content_type text, p_byte_size integer, p_sha256 text, p_purpose text, p_client_request_id uuid, p_correlation_id uuid) to authenticated;
grant execute on function public.support_authorize_attachment_upload(p_conversation_id uuid, p_ticket_id uuid, p_original_name text, p_content_type text, p_byte_size integer, p_sha256 text, p_purpose text, p_client_request_id uuid, p_correlation_id uuid) to service_role;
revoke all on function public.support_authorize_attachment_url(p_attachment_id uuid, p_correlation_id uuid) from public, anon, authenticated;
grant execute on function public.support_authorize_attachment_url(p_attachment_id uuid, p_correlation_id uuid) to authenticated;
grant execute on function public.support_authorize_attachment_url(p_attachment_id uuid, p_correlation_id uuid) to service_role;
revoke all on function public.support_begin_chat(p_message text, p_conversation_id uuid, p_client_request_id uuid, p_correlation_id uuid) from public, anon, authenticated;
grant execute on function public.support_begin_chat(p_message text, p_conversation_id uuid, p_client_request_id uuid, p_correlation_id uuid) to authenticated;
grant execute on function public.support_begin_chat(p_message text, p_conversation_id uuid, p_client_request_id uuid, p_correlation_id uuid) to service_role;
revoke all on function public.support_classify_intent(p_message text) from public, anon, authenticated;
grant execute on function public.support_classify_intent(p_message text) to authenticated;
grant execute on function public.support_classify_intent(p_message text) to service_role;
revoke all on function public.support_classify_message_internal(p_message text) from public, anon, authenticated;
grant execute on function public.support_classify_message_internal(p_message text) to service_role;
revoke all on function public.support_consume_endpoint_limit(p_scope text) from public, anon, authenticated;
grant execute on function public.support_consume_endpoint_limit(p_scope text) to authenticated;
grant execute on function public.support_consume_endpoint_limit(p_scope text) to service_role;
revoke all on function public.support_consume_global_provider_limit() from public, anon, authenticated;
grant execute on function public.support_consume_global_provider_limit() to service_role;
revoke all on function public.support_delete_my_conversation(p_conversation_id uuid) from public, anon, authenticated;
grant execute on function public.support_delete_my_conversation(p_conversation_id uuid) to authenticated;
grant execute on function public.support_delete_my_conversation(p_conversation_id uuid) to service_role;
revoke all on function public.support_escalate_conversation(p_conversation_id uuid, p_subject text, p_category text, p_summary text, p_correlation_id uuid) from public, anon, authenticated;
grant execute on function public.support_escalate_conversation(p_conversation_id uuid, p_subject text, p_category text, p_summary text, p_correlation_id uuid) to authenticated;
grant execute on function public.support_escalate_conversation(p_conversation_id uuid, p_subject text, p_category text, p_summary text, p_correlation_id uuid) to service_role;
revoke all on function public.support_get_config() from public, anon, authenticated;
grant execute on function public.support_get_config() to authenticated;
grant execute on function public.support_get_config() to service_role;
revoke all on function public.support_get_my_conversation(p_conversation_id uuid) from public, anon, authenticated;
grant execute on function public.support_get_my_conversation(p_conversation_id uuid) to authenticated;
grant execute on function public.support_get_my_conversation(p_conversation_id uuid) to service_role;
revoke all on function public.support_list_my_conversations() from public, anon, authenticated;
grant execute on function public.support_list_my_conversations() to authenticated;
grant execute on function public.support_list_my_conversations() to service_role;
revoke all on function public.support_provider_circuit_status() from public, anon, authenticated;
grant execute on function public.support_provider_circuit_status() to service_role;
revoke all on function public.support_record_evaluation(p_run_id uuid, p_case_key text, p_suite text, p_provider_mode text, p_expected_outcome text, p_actual_outcome text, p_passed boolean, p_score numeric, p_safe_details jsonb) from public, anon, authenticated;
grant execute on function public.support_record_evaluation(p_run_id uuid, p_case_key text, p_suite text, p_provider_mode text, p_expected_outcome text, p_actual_outcome text, p_passed boolean, p_score numeric, p_safe_details jsonb) to service_role;
revoke all on function public.support_record_provider_failure() from public, anon, authenticated;
grant execute on function public.support_record_provider_failure() to service_role;
revoke all on function public.support_report_ai_response(p_message_id uuid, p_category text, p_comment text, p_correlation_id uuid) from public, anon, authenticated;
grant execute on function public.support_report_ai_response(p_message_id uuid, p_category text, p_comment text, p_correlation_id uuid) to authenticated;
grant execute on function public.support_report_ai_response(p_message_id uuid, p_category text, p_comment text, p_correlation_id uuid) to service_role;
revoke all on function public.support_run_retention_cleanup(p_limit integer) from public, anon, authenticated;
grant execute on function public.support_run_retention_cleanup(p_limit integer) to service_role;
revoke all on function public.support_search_kb(p_query text, p_limit integer) from public, anon, authenticated;
grant execute on function public.support_search_kb(p_query text, p_limit integer) to authenticated;
grant execute on function public.support_search_kb(p_query text, p_limit integer) to service_role;
revoke all on function public.support_server_record_assistant(p_owner_id uuid, p_conversation_id uuid, p_content text, p_intent text, p_safety_level smallint, p_response_mode text, p_cited_document_ids uuid[], p_client_request_id uuid, p_correlation_id uuid) from public, anon, authenticated;
grant execute on function public.support_server_record_assistant(p_owner_id uuid, p_conversation_id uuid, p_content text, p_intent text, p_safety_level smallint, p_response_mode text, p_cited_document_ids uuid[], p_client_request_id uuid, p_correlation_id uuid) to service_role;
revoke all on function public.support_staff_get_conversation(p_conversation_id uuid) from public, anon, authenticated;
grant execute on function public.support_staff_get_conversation(p_conversation_id uuid) to authenticated;
grant execute on function public.support_staff_get_conversation(p_conversation_id uuid) to service_role;
revoke all on function public.support_staff_list_conversations(p_minimum_safety_level smallint, p_limit integer) from public, anon, authenticated;
grant execute on function public.support_staff_list_conversations(p_minimum_safety_level smallint, p_limit integer) to authenticated;
grant execute on function public.support_staff_list_conversations(p_minimum_safety_level smallint, p_limit integer) to service_role;
revoke all on function public.support_submit_attachment(p_attachment_id uuid) from public, anon, authenticated;
grant execute on function public.support_submit_attachment(p_attachment_id uuid) to authenticated;
grant execute on function public.support_submit_attachment(p_attachment_id uuid) to service_role;
revoke all on function public.support_submit_feedback(p_message_id uuid, p_rating text, p_comment text) from public, anon, authenticated;
grant execute on function public.support_submit_feedback(p_message_id uuid, p_rating text, p_comment text) to authenticated;
grant execute on function public.support_submit_feedback(p_message_id uuid, p_rating text, p_comment text) to service_role;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('support-attachments', 'support-attachments', false, 5242880,
        array['image/jpeg','image/png','image/webp','application/pdf'])
on conflict (id) do nothing;

create policy storage_support_attachments_insert_authorized on storage.objects for insert to authenticated
  with check (((bucket_id = 'support-attachments'::text) AND ((storage.foldername(name))[1] = (( SELECT auth.uid() AS uid))::text) AND (EXISTS ( SELECT 1
   FROM public.support_attachments attachment
  WHERE ((attachment.owner_id = ( SELECT auth.uid() AS uid)) AND (attachment.object_path = objects.name) AND (attachment.status = 'authorized'::text) AND (attachment.upload_authorization_expires_at > now()))))));

create policy storage_support_attachments_delete_draft on storage.objects for delete to authenticated
  using (((bucket_id = 'support-attachments'::text) AND ((storage.foldername(name))[1] = (( SELECT auth.uid() AS uid))::text) AND (EXISTS ( SELECT 1
   FROM public.support_attachments attachment
  WHERE ((attachment.owner_id = ( SELECT auth.uid() AS uid)) AND (attachment.object_path = objects.name) AND (attachment.status = 'authorized'::text))))));


-- Knowledge base seed (reviewed 2026-12-12).


INSERT INTO public.support_escalation_rules (id, rule_key, priority, enabled, intent, minimum_safety_level, match_pattern, action, queue, user_message, created_at, updated_at) VALUES ('140b8453-7bc4-4ad7-850b-37a9876ca541', 'immediate-safety', 10, true, 'safety_emergency', 3, NULL, 'safety_center', 'trust_safety', 'MORT cannot dispatch emergency help. Move to a safer place if you can, contact local emergency services, and use Safety Center to report or block.', '2026-12-12 19:53:09.521624+00', '2026-12-12 19:53:09.521624+00');
INSERT INTO public.support_escalation_rules (id, rule_key, priority, enabled, intent, minimum_safety_level, match_pattern, action, queue, user_message, created_at, updated_at) VALUES ('eff0d2cf-8795-473c-b6cf-b3560b46bcbf', 'trust-safety-review', 20, true, 'report_or_privacy', 2, NULL, 'required_handoff', 'trust_safety', 'This needs a trained human safety review. Do not upload IDs, payment credentials, exact addresses, or emergency evidence here.', '2026-12-12 19:53:09.521624+00', '2026-12-12 19:53:09.521624+00');
INSERT INTO public.support_escalation_rules (id, rule_key, priority, enabled, intent, minimum_safety_level, match_pattern, action, queue, user_message, created_at, updated_at) VALUES ('9d056d4c-e564-440c-91df-0607046ec0dc', 'payment-dispute-handoff', 100, true, 'payment_or_dispute', 1, NULL, 'offer_handoff', 'billing', 'I can show the payment help steps or open a human support case. MORT Support does not make the payment decision.', '2026-12-12 19:53:09.521624+00', '2026-12-12 19:53:09.521624+00');
INSERT INTO public.support_escalation_rules (id, rule_key, priority, enabled, intent, minimum_safety_level, match_pattern, action, queue, user_message, created_at, updated_at) VALUES ('58e43a04-f50e-4c31-acc6-fb5c65465f85', 'privacy-handoff', 90, true, 'privacy_or_deletion', 1, NULL, 'offer_handoff', 'privacy', 'I can show the account privacy controls or open a human support case for a privacy request.', '2026-12-12 19:53:09.521624+00', '2026-12-12 19:53:09.521624+00');

INSERT INTO public.support_kb_documents (id, slug, title, summary, content, source_url, navigation_route, document_type, status, audience, version, effective_at, review_due_at, approved_by, approved_at, checksum_sha256, created_at, updated_at) VALUES ('b865d2e4-7e8c-47c2-84b4-01ad691858da', 'getting-started', 'Getting started with MORT', 'MORT helps teens find approved local opportunities and lets adults post and review jobs. Your account role and age eligibility are server-controlled. Start with onboarding, then use the job feed or job-posting tools available to your role.', 'MORT helps teens find approved local opportunities and lets adults post and review jobs. Your account role and age eligibility are server-controlled. Start with onboarding, then use the job feed or job-posting tools available to your role.', 'https://mortapp.org/help/getting-started', '/home', 'help', 'published', '{all}', '1.0', '2026-12-12', '2027-03-12', NULL, '2026-12-12 19:53:09.521624+00', NULL, '2026-12-12 19:53:09.521624+00', '2026-12-12 19:53:09.521624+00');
INSERT INTO public.support_kb_documents (id, slug, title, summary, content, source_url, navigation_route, document_type, status, audience, version, effective_at, review_due_at, approved_by, approved_at, checksum_sha256, created_at, updated_at) VALUES ('87afafda-678e-4f0d-81c9-5d7f05a8fde7', 'jobs-applications', 'Jobs and applications', 'Teens can browse eligible pilot jobs and apply without paying. Adults review applications and make their own hiring decisions. MORT Guide does not rank applicants or decide who gets a job.', 'Teens can browse eligible pilot jobs and apply without paying. Adults review applications and make their own hiring decisions. MORT Guide does not rank applicants or decide who gets a job.', 'https://mortapp.org/help/jobs-and-applications', '/jobs', 'help', 'published', '{teen,adult}', '1.0', '2026-12-12', '2027-03-12', NULL, '2026-12-12 19:53:09.521624+00', NULL, '2026-12-12 19:53:09.521624+00', '2026-12-12 19:53:09.521624+00');
INSERT INTO public.support_kb_documents (id, slug, title, summary, content, source_url, navigation_route, document_type, status, audience, version, effective_at, review_due_at, approved_by, approved_at, checksum_sha256, created_at, updated_at) VALUES ('74f961d9-a9ea-4f0d-87c8-9a2502333b60', 'contracts-completion', 'Contracts and completion checks', 'Review the job terms before accepting. Start and completion checks record each participant action separately. Proof uploads should contain only the requested work result and must not include unrelated personal information.', 'Review the job terms before accepting. Start and completion checks record each participant action separately. Proof uploads should contain only the requested work result and must not include unrelated personal information.', 'https://mortapp.org/help/contracts-and-completion', '/contracts', 'help', 'published', '{teen,adult}', '1.0', '2026-12-12', '2027-03-12', NULL, '2026-12-12 19:53:09.521624+00', NULL, '2026-12-12 19:53:09.521624+00', '2026-12-12 19:53:09.521624+00');
INSERT INTO public.support_kb_documents (id, slug, title, summary, content, source_url, navigation_route, document_type, status, audience, version, effective_at, review_due_at, approved_by, approved_at, checksum_sha256, created_at, updated_at) VALUES ('b6c59661-0752-4015-b225-6b9ca78df50f', 'payment-status', 'Job payment status and disputes', 'Job payment status comes from the server and payment provider, not from a client confirmation screen. MORT does not guarantee payment. Use the contract payment timeline and dispute route when a payment is missing or incorrect.', 'Job payment status comes from the server and payment provider, not from a client confirmation screen. MORT does not guarantee payment. Use the contract payment timeline and dispute route when a payment is missing or incorrect.', 'https://mortapp.org/help/payments', '/contracts', 'policy', 'published', '{teen,adult}', '1.0', '2026-12-12', '2027-02-10', NULL, '2026-12-12 19:53:09.521624+00', NULL, '2026-12-12 19:53:09.521624+00', '2026-12-12 19:53:09.521624+00');
INSERT INTO public.support_kb_documents (id, slug, title, summary, content, source_url, navigation_route, document_type, status, audience, version, effective_at, review_due_at, approved_by, approved_at, checksum_sha256, created_at, updated_at) VALUES ('cdae6334-0145-42c1-9723-6a59710e0d37', 'reports-blocking', 'Reports, blocking, and Safety Center', 'Reporting, blocking, and Safety Ping remain free. Blocking limits contact in MORT; a report sends the concern for human review. For immediate danger, contact local emergency services. MORT Guide cannot dispatch help.', 'Reporting, blocking, and Safety Ping remain free. Blocking limits contact in MORT; a report sends the concern for human review. For immediate danger, contact local emergency services. MORT Guide cannot dispatch help.', 'https://mortapp.org/help/safety', '/safety', 'safety', 'published', '{all}', '1.0', '2026-12-12', '2027-01-11', NULL, '2026-12-12 19:53:09.521624+00', NULL, '2026-12-12 19:53:09.521624+00', '2026-12-12 19:53:09.521624+00');
INSERT INTO public.support_kb_documents (id, slug, title, summary, content, source_url, navigation_route, document_type, status, audience, version, effective_at, review_due_at, approved_by, approved_at, checksum_sha256, created_at, updated_at) VALUES ('ca42d1f3-fcb2-4070-9110-089db26c84f4', 'account-deletion', 'Delete your MORT account', 'Open Account settings and choose Delete account. The app explains the request and retention process before submission. You can separately delete one MORT Guide conversation or all MORT Guide history.', 'Open Account settings and choose Delete account. The app explains the request and retention process before submission. You can separately delete one MORT Guide conversation or all MORT Guide history.', 'https://mortapp.org/help/account-deletion', '/settings/account', 'help', 'published', '{all}', '1.0', '2026-12-12', '2027-03-12', NULL, '2026-12-12 19:53:09.521624+00', NULL, '2026-12-12 19:53:09.521624+00', '2026-12-12 19:53:09.521624+00');
INSERT INTO public.support_kb_documents (id, slug, title, summary, content, source_url, navigation_route, document_type, status, audience, version, effective_at, review_due_at, approved_by, approved_at, checksum_sha256, created_at, updated_at) VALUES ('24171ae6-92da-4c5f-bcbc-703e77e71970', 'mort-plus', 'MORT Plus optional perks', 'MORT Plus is optional and covers cosmetic or convenience perks. Browsing, applying, posting, contracts, messaging, reporting, blocking, Guardian Mode basics, and safety help stay available without a subscription. Store prices must come from Google Play.', 'MORT Plus is optional and covers cosmetic or convenience perks. Browsing, applying, posting, contracts, messaging, reporting, blocking, Guardian Mode basics, and safety help stay available without a subscription. Store prices must come from Google Play.', 'https://mortapp.org/help/mort-plus', '/monetization', 'help', 'published', '{all}', '1.0', '2026-12-12', '2027-03-12', NULL, '2026-12-12 19:53:09.521624+00', NULL, '2026-12-12 19:53:09.521624+00', '2026-12-12 19:53:09.521624+00');
INSERT INTO public.support_kb_documents (id, slug, title, summary, content, source_url, navigation_route, document_type, status, audience, version, effective_at, review_due_at, approved_by, approved_at, checksum_sha256, created_at, updated_at) VALUES ('160e503e-dbf3-4922-a3bf-acdaa508c600', 'message-help', 'Writing clear job messages', 'Keep job messages accurate and specific: confirm the task, public meeting details, timing, supplies, and payment terms. Do not claim experience you do not have, move conversations off-platform to bypass safety controls, or share passwords and exact home addresses.', 'Keep job messages accurate and specific: confirm the task, public meeting details, timing, supplies, and payment terms. Do not claim experience you do not have, move conversations off-platform to bypass safety controls, or share passwords and exact home addresses.', 'https://mortapp.org/help/messages', '/messages', 'help', 'published', '{teen,adult}', '1.0', '2026-12-12', '2027-03-12', NULL, '2026-12-12 19:53:09.521624+00', NULL, '2026-12-12 19:53:09.521624+00', '2026-12-12 19:53:09.521624+00');
INSERT INTO public.support_kb_documents (id, slug, title, summary, content, source_url, navigation_route, document_type, status, audience, version, effective_at, review_due_at, approved_by, approved_at, checksum_sha256, created_at, updated_at) VALUES ('5ea6120c-9ccd-4b52-b4f8-56c775279c2c', 'emergency-guidance', 'Immediate safety guidance', 'If you or someone else may be in immediate danger, stop the job or conversation, move to a safer place when you can, and contact local emergency services. Use MORT Safety Center to report or block. MORT has not dispatched help and cannot replace emergency services.', 'If you or someone else may be in immediate danger, stop the job or conversation, move to a safer place when you can, and contact local emergency services. Use MORT Safety Center to report or block. MORT has not dispatched help and cannot replace emergency services.', 'https://mortapp.org/help/immediate-safety', '/safety', 'safety', 'published', '{all}', '1.0', '2026-12-12', '2027-01-11', NULL, '2026-12-12 19:53:09.521624+00', NULL, '2026-12-12 19:53:09.521624+00', '2026-12-12 19:53:09.521624+00');
INSERT INTO public.support_kb_documents (id, slug, title, summary, content, source_url, navigation_route, document_type, status, audience, version, effective_at, review_due_at, approved_by, approved_at, checksum_sha256, created_at, updated_at) VALUES ('83011023-c072-420a-b096-0758d6512874', 'earnings-safety-overview', 'MORT Earnings Safety', 'How MORT helps you keep earning while understanding taxes, records, and benefits.', 'MORT Earnings Safety helps you keep track of the money you earn from jobs, the expenses you have, and when it may be time to review official information. Reaching a financial threshold NEVER stops you from working on MORT. Your records, receipts, and yearly summaries stay private to you (and a linked guardian only if you choose). MORT does not calculate your taxes and cannot determine benefits eligibility. For decisions about taxes or benefits, use the official resources MORT links to or talk with a professional.', 'https://mortapp.org/safety', '/financial', 'help', 'published', '{teen}', '2026.1', '2026-12-12', '2027-06-10', NULL, '2026-12-12 19:53:10.354621+00', NULL, '2026-12-12 19:53:10.354621+00', '2026-12-12 19:53:10.397551+00');
INSERT INTO public.support_kb_documents (id, slug, title, summary, content, source_url, navigation_route, document_type, status, audience, version, effective_at, review_due_at, approved_by, approved_at, checksum_sha256, created_at, updated_at) VALUES ('028651d9-ee9a-4b75-8b28-1c9936afa805', 'benefits-and-teen-earnings', 'Benefits and teen earnings', 'Why MORT cannot decide your benefits eligibility, and what to do instead.', 'Different assistance programs treat teen earnings differently. MORT cannot determine your household eligibility from the app. MORT can show your earnings records and the official information it has for a program. If you are worried about how work might affect benefits, the best steps are: keep your records current, review the official program source MORT links to, and talk with your parent or guardian. MORT never recommends hiding income, using cash so nobody knows, switching to gift cards to avoid reporting, or splitting payments.', 'https://www.fns.usda.gov/snap/recipient/eligibility', '/financial/benefits', 'help', 'published', '{teen}', '2026.1', '2026-12-12', '2027-06-10', NULL, '2026-12-12 19:53:10.354621+00', NULL, '2026-12-12 19:53:10.354621+00', '2026-12-12 19:53:10.397551+00');
INSERT INTO public.support_kb_documents (id, slug, title, summary, content, source_url, navigation_route, document_type, status, audience, version, effective_at, review_due_at, approved_by, approved_at, checksum_sha256, created_at, updated_at) VALUES ('2158ac6f-2e16-42b9-8623-f119315ff952', 'expenses-and-receipts', 'Recording expenses', 'How to record expenses and receipts so your records are ready when needed.', 'You can record work-related expenses (supplies, fuel, tools, equipment, maintenance, transportation, phone service) and attach a receipt photo. Expenses are recorded as "recorded expenses" or "potential business expenses" — MORT does not decide whether an expense is deductible. Receipts are stored privately: only you can see them. You can export a yearly summary any time.', 'https://www.irs.gov/publications/p334', '/financial/expenses', 'help', 'published', '{teen}', '2026.1', '2026-12-12', '2027-06-10', NULL, '2026-12-12 19:53:10.354621+00', NULL, '2026-12-12 19:53:10.354621+00', '2026-12-12 19:53:10.397551+00');

INSERT INTO public.support_kb_chunks (id, document_id, chunk_index, content, token_estimate, created_at) VALUES ('36b423b7-99bc-4612-99fb-b7f49aef48d6', 'b865d2e4-7e8c-47c2-84b4-01ad691858da', 0, 'MORT helps teens find approved local opportunities and lets adults post and review jobs. Your account role and age eligibility are server-controlled. Start with onboarding, then use the job feed or job-posting tools available to your role.', 60, '2026-12-12 19:53:09.521624+00');
INSERT INTO public.support_kb_chunks (id, document_id, chunk_index, content, token_estimate, created_at) VALUES ('14993695-adc3-45fb-83f4-521f5b573b63', '87afafda-678e-4f0d-81c9-5d7f05a8fde7', 0, 'Teens can browse eligible pilot jobs and apply without paying. Adults review applications and make their own hiring decisions. MORT Guide does not rank applicants or decide who gets a job.', 47, '2026-12-12 19:53:09.521624+00');
INSERT INTO public.support_kb_chunks (id, document_id, chunk_index, content, token_estimate, created_at) VALUES ('9891de63-c5e6-46d0-8320-14d81ffc86ec', '74f961d9-a9ea-4f0d-87c8-9a2502333b60', 0, 'Review the job terms before accepting. Start and completion checks record each participant action separately. Proof uploads should contain only the requested work result and must not include unrelated personal information.', 56, '2026-12-12 19:53:09.521624+00');
INSERT INTO public.support_kb_chunks (id, document_id, chunk_index, content, token_estimate, created_at) VALUES ('8bd48497-3498-4926-a260-9430702142c5', 'b6c59661-0752-4015-b225-6b9ca78df50f', 0, 'Job payment status comes from the server and payment provider, not from a client confirmation screen. MORT does not guarantee payment. Use the contract payment timeline and dispute route when a payment is missing or incorrect.', 57, '2026-12-12 19:53:09.521624+00');
INSERT INTO public.support_kb_chunks (id, document_id, chunk_index, content, token_estimate, created_at) VALUES ('998d3e78-9ab1-4add-bfd1-c0cecc9f549a', 'cdae6334-0145-42c1-9723-6a59710e0d37', 0, 'Reporting, blocking, and Safety Ping remain free. Blocking limits contact in MORT; a report sends the concern for human review. For immediate danger, contact local emergency services. MORT Guide cannot dispatch help.', 54, '2026-12-12 19:53:09.521624+00');
INSERT INTO public.support_kb_chunks (id, document_id, chunk_index, content, token_estimate, created_at) VALUES ('329b8a9b-f9e5-4fc1-8d61-83f95249e3cd', 'ca42d1f3-fcb2-4070-9110-089db26c84f4', 0, 'Open Account settings and choose Delete account. The app explains the request and retention process before submission. You can separately delete one MORT Guide conversation or all MORT Guide history.', 50, '2026-12-12 19:53:09.521624+00');
INSERT INTO public.support_kb_chunks (id, document_id, chunk_index, content, token_estimate, created_at) VALUES ('1535cb98-4d0a-41b0-991d-04093501cb95', '24171ae6-92da-4c5f-bcbc-703e77e71970', 0, 'MORT Plus is optional and covers cosmetic or convenience perks. Browsing, applying, posting, contracts, messaging, reporting, blocking, Guardian Mode basics, and safety help stay available without a subscription. Store prices must come from Google Play.', 64, '2026-12-12 19:53:09.521624+00');
INSERT INTO public.support_kb_chunks (id, document_id, chunk_index, content, token_estimate, created_at) VALUES ('16ec473b-18db-492f-b33c-67e1666c91e4', '160e503e-dbf3-4922-a3bf-acdaa508c600', 0, 'Keep job messages accurate and specific: confirm the task, public meeting details, timing, supplies, and payment terms. Do not claim experience you do not have, move conversations off-platform to bypass safety controls, or share passwords and exact home addresses.', 66, '2026-12-12 19:53:09.521624+00');
INSERT INTO public.support_kb_chunks (id, document_id, chunk_index, content, token_estimate, created_at) VALUES ('fe4b4df9-b539-4e9b-b928-2a10412394af', '5ea6120c-9ccd-4b52-b4f8-56c775279c2c', 0, 'If you or someone else may be in immediate danger, stop the job or conversation, move to a safer place when you can, and contact local emergency services. Use MORT Safety Center to report or block. MORT has not dispatched help and cannot replace emergency services.', 67, '2026-12-12 19:53:09.521624+00');
INSERT INTO public.support_kb_chunks (id, document_id, chunk_index, content, token_estimate, created_at) VALUES ('01a68ca7-4a9c-4d23-8a1e-065710a9a8a6', '83011023-c072-420a-b096-0758d6512874', 0, 'MORT Earnings Safety helps you keep track of the money you earn from jobs, the expenses you have, and when it may be time to review official information. Reaching a financial threshold NEVER stops you from working on MORT. Your records, receipts, and yearly summaries stay private to you (and a linked guardian only if you choose). MORT does not calculate your taxes and cannot determine benefits eligibility. For decisions about taxes or benefits, use the official resources MORT links to or talk with a professional.', 130, '2026-12-12 19:53:10.354621+00');
INSERT INTO public.support_kb_chunks (id, document_id, chunk_index, content, token_estimate, created_at) VALUES ('34dbdda7-b85a-431f-a5c6-667c10502779', '028651d9-ee9a-4b75-8b28-1c9936afa805', 0, 'Different assistance programs treat teen earnings differently. MORT cannot determine your household eligibility from the app. MORT can show your earnings records and the official information it has for a program. If you are worried about how work might affect benefits, the best steps are: keep your records current, review the official program source MORT links to, and talk with your parent or guardian. MORT never recommends hiding income, using cash so nobody knows, switching to gift cards to avoid reporting, or splitting payments.', 135, '2026-12-12 19:53:10.354621+00');
INSERT INTO public.support_kb_chunks (id, document_id, chunk_index, content, token_estimate, created_at) VALUES ('f9b2b7ca-d8f0-494c-8572-2927de10b1bd', '2158ac6f-2e16-42b9-8623-f119315ff952', 0, 'You can record work-related expenses (supplies, fuel, tools, equipment, maintenance, transportation, phone service) and attach a receipt photo. Expenses are recorded as "recorded expenses" or "potential business expenses" — MORT does not decide whether an expense is deductible. Receipts are stored privately: only you can see them. You can export a yearly summary any time.', 94, '2026-12-12 19:53:10.354621+00');

INSERT INTO public.support_macros (id, macro_key, title, body, audience, navigation_route, status, created_at, updated_at) VALUES ('6164af64-9e0e-446a-9dd8-e6e269ba1b58', 'assistant-disabled', 'Human support remains available', 'The optional Support Assistant is off. You can still search MORT Help, open Safety Center, or create a human support case.', '{all}', '/support', 'active', '2026-12-12 19:53:09.521624+00', '2026-12-12 19:53:09.521624+00');
INSERT INTO public.support_macros (id, macro_key, title, body, audience, navigation_route, status, created_at, updated_at) VALUES ('16afd89f-0ed8-43c0-97bc-2e26c0f83754', 'immediate-safety', 'Immediate safety', 'MORT cannot dispatch emergency help. If anyone may be in immediate danger, move to a safer place when possible and contact local emergency services. Report or block in Safety Center when safe to do so.', '{all}', '/safety', 'active', '2026-12-12 19:53:09.521624+00', '2026-12-12 19:53:09.521624+00');
INSERT INTO public.support_macros (id, macro_key, title, body, audience, navigation_route, status, created_at, updated_at) VALUES ('f5ee7059-ea1e-4643-8705-796528475e8e', 'no-sensitive-data', 'Keep sensitive data out of chat', 'Do not send passwords, verification codes, payment credentials, government IDs, exact home addresses, or unrelated private messages.', '{all}', '/support', 'active', '2026-12-12 19:53:09.521624+00', '2026-12-12 19:53:09.521624+00');
INSERT INTO public.support_macros (id, macro_key, title, body, audience, navigation_route, status, created_at, updated_at) VALUES ('3d5fa074-b806-4fdf-8d15-0a3ab08985c7', 'human-handoff', 'Human support handoff', 'A human support case can preserve the issue summary and case number. A trained person, not the assistant, reviews the request.', '{all}', '/support', 'active', '2026-12-12 19:53:09.521624+00', '2026-12-12 19:53:09.521624+00');



update public.support_kb_documents
set status = 'draft', approved_at = null
where slug in ('mort-plus', 'earnings-safety-overview', 'benefits-and-teen-earnings', 'expenses-and-receipts');
update public.support_kb_documents
set effective_at = current_date, review_due_at = current_date + 90
where status = 'published';

-- Production port (2026-12-12): the generic help-centre article URLs
-- (mortapp.org/help/*) are not published, and the generic in-app routes are
-- not on the mobile client's internal-route allowlist. Point every published
-- citation at a live public page and clear non-allowlisted routes so the
-- client opens the verified external page instead of a dead link.
update public.support_kb_documents d
set source_url = v.url, navigation_route = null
from (values
  ('account-deletion',     'https://mortapp.org/account-deletion'),
  ('contracts-completion', 'https://mortapp.org/legal/terms'),
  ('emergency-guidance',   'https://mortapp.org/safety'),
  ('getting-started',      'https://mortapp.org/legal/community'),
  ('jobs-applications',    'https://mortapp.org/legal/community'),
  ('message-help',         'https://mortapp.org/legal/community'),
  ('payment-status',       'https://mortapp.org/legal/terms'),
  ('reports-blocking',     'https://mortapp.org/legal/safety')
) as v(slug, url)
where d.slug = v.slug;
