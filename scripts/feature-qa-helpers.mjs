import { randomBytes, randomUUID } from "node:crypto";
import { createClient } from "@supabase/supabase-js";
import pg from "pg";

export const supabaseUrl = required("EXPO_PUBLIC_SUPABASE_URL");
export const projectRef =
  process.env.MORT_SUPABASE_PROJECT_REF ||
  new URL(supabaseUrl).hostname.split(".")[0] ||
  "local";
export const anonKey = required("EXPO_PUBLIC_SUPABASE_ANON_KEY");
const serviceRoleKey = required("SUPABASE_SERVICE_ROLE_KEY");
const dbUrl = process.env.SUPABASE_DB_URL || "";
const dbPassword = process.env.SUPABASE_DB_PASSWORD || "";
const localQa = process.env.MORT_QA_LOCAL_SUPABASE === "true";

if (!localQa && supabaseUrl !== `https://${projectRef}.supabase.co`) {
  throw new Error(`EXPO_PUBLIC_SUPABASE_URL must target ${projectRef}.`);
}
if (!dbUrl && !dbPassword) {
  throw new Error("Missing SUPABASE_DB_URL or SUPABASE_DB_PASSWORD.");
}

export const serviceClient = createClient(supabaseUrl, serviceRoleKey, {
  auth: { persistSession: false, autoRefreshToken: false },
});

function required(name) {
  const value = process.env[name];
  if (!value) throw new Error(`Missing required environment variable: ${name}`);
  return value;
}

function createDatabaseClient() {
  if (dbUrl) {
    const localConnection =
      /^postgres(?:ql)?:\/\/[^@]+@(?:127\.0\.0\.1|localhost):/i.test(dbUrl);
    return new pg.Client({
      connectionString: dbUrl,
      ssl: localConnection ? false : { rejectUnauthorized: false },
    });
  }
  return new pg.Client({
    host: `db.${projectRef}.supabase.co`,
    port: 5432,
    database: "postgres",
    user: "postgres",
    password: dbPassword,
    ssl: { rejectUnauthorized: false },
  });
}


export function assertQa(condition, message) {
  if (!condition) throw new Error(message);
}

export function qaLog(scope, message) {
  console.log(`[${scope}] PASS: ${message}`);
}

// Diagnostic logging for the QA suite. The multi-user isolation test prints the
// raw RPC response for application-status changes so an assertion failure
// distinguishes a real authorization leak (ok: true) from an envelope or
// contract error (PostgREST error / unexpected code).
export function qaDiag(tag, payload) {
  console.log(`[qa-diag] ${tag}: ${JSON.stringify(payload)}`);
}

export async function sendSafeMessage(client, threadId, body, requestId = randomUUID()) {
  return client.rpc("send_safe_message_v2", {
    p_thread_id: threadId,
    p_body: body,
    p_client_request_id: requestId,
  });
}

export async function withDatabase(run) {
  const database = createDatabaseClient();
  // Active queries still reject; this prevents a later socket close from
  // bypassing the caller's cleanup/finally path as an unhandled EventEmitter.
  database.on("error", () => {});
  await database.connect();
  try {
    return await run(database);
  } finally {
    await database.end();
  }
}

export async function removeQaModerationEvent(resourceId, userId) {
  const database = createDatabaseClient();
  database.on("error", () => {});
  await database.connect();
  try {
    const result = await database.query(
      `
        delete from public.ai_moderation_events
        where resource_type = 'job_draft'
          and resource_id = $1
          and user_id = $2
      `,
      [resourceId, userId],
    );
    if (result.rowCount !== 1) {
      throw new Error(`Expected to remove one QA moderation event; removed ${result.rowCount}.`);
    }
  } finally {
    await database.end();
  }
}

export async function cleanupQaRestrictedData(userIds) {
  if (!Array.isArray(userIds) || userIds.length === 0) return;
  await withDatabase(async (database) => {
    await database.query("begin");
    try {
      await database.query("select set_config('mort.internal_update', 'true', true)");
      await database.query(
        `delete from public.job_management_requests
         where actor_id = any($1::uuid[])
            or job_id in (
              select id from public.jobs where poster_id = any($1::uuid[])
            )`,
        [userIds],
      );
      await database.query(
        `delete from public.job_execution_events event
         where event.actor_id = any($1::uuid[])
            or event.application_id in (
              select application.id
              from public.applications application
              join public.jobs job on job.id = application.job_id
              where application.teen_id = any($1::uuid[])
                 or job.poster_id = any($1::uuid[])
            )`,
        [userIds],
      );
      await database.query(
        "delete from public.rate_limit_events where user_id = any($1::uuid[])",
        [userIds],
      );
      await database.query(
        `
          create temporary table qa_restricted_incidents (
            id uuid primary key
          ) on commit drop
        `,
      );
      await database.query(
        `
          create temporary table qa_legal_trust_contracts (
            id uuid primary key
          ) on commit drop
        `,
      );
      await database.query(
        `
          create temporary table qa_support_tickets (
            id uuid primary key
          ) on commit drop
        `,
      );
      await database.query(
        `
          insert into qa_support_tickets (id)
          select id from public.support_tickets
          where requester_id = any($1::uuid[])
        `,
        [userIds],
      );
      await database.query(
        `
          insert into qa_legal_trust_contracts (id)
          select contract.id
          from public.job_contracts contract
          where contract.teen_id = any($1::uuid[])
             or contract.adult_id = any($1::uuid[])
        `,
        [userIds],
      );
      await database.query(
        `
          create temporary table qa_legal_trust_disputes (
            id uuid primary key
          ) on commit drop
        `,
      );
      await database.query(
        `
          insert into qa_legal_trust_disputes (id)
          select dispute.id
          from public.payment_disputes dispute
          where dispute.contract_id in (select id from qa_legal_trust_contracts)
             or dispute.worker_id = any($1::uuid[])
             or dispute.poster_id = any($1::uuid[])
        `,
        [userIds],
      );
      await database.query(
        `
          insert into qa_restricted_incidents (id)
          select distinct incident.id
          from public.safety_incidents incident
          where incident.reporter_id = any($1::uuid[])
             or incident.subject_user_id = any($1::uuid[])
             or exists (
               select 1
               from public.incident_participants participant
               where participant.incident_id = incident.id
                 and participant.user_id = any($1::uuid[])
             )
             or exists (
               select 1
               from public.safety_reports report
               where report.id = incident.initial_safety_report_id
                 and (
                   report.reporter_id = any($1::uuid[])
                   or report.reported_user_id = any($1::uuid[])
                 )
             )
        `,
        [userIds],
      );
      await database.query(
        `
          delete from public.verification_audit_events
          where verification_id in (
            select id from public.identity_verifications
            where user_id = any($1::uuid[])
          )
        `,
        [userIds],
      );
      await database.query(
        `
          delete from public.identity_verification_evidence
          where verification_id in (
            select id from public.identity_verifications
            where user_id = any($1::uuid[])
          )
        `,
        [userIds],
      );
      await database.query(
        "delete from public.message_safety_evidence where sender_id = any($1::uuid[])",
        [userIds],
      );
      await database.query(
        "delete from public.payment_evidence_export_events where dispute_id in (select id from qa_legal_trust_disputes)",
      );
      await database.query(
        `delete from public.support_evidence_access_events
         where evidence_id in (
           select id from public.support_evidence_attachments
           where owner_id = any($1::uuid[])
              or ticket_id in (select id from qa_support_tickets)
         )`,
        [userIds],
      );
      await database.query(
        `delete from public.support_evidence_attachments
         where owner_id = any($1::uuid[])
            or ticket_id in (select id from qa_support_tickets)`,
        [userIds],
      );
      await database.query(
        `delete from public.support_ai_feedback
         where owner_id = any($1::uuid[])
            or conversation_id in (
              select id from public.support_conversations
              where owner_id = any($1::uuid[])
            )`,
        [userIds],
      );
      await database.query(
        `delete from public.support_ai_incidents
         where owner_id = any($1::uuid[])
            or conversation_id in (
              select id from public.support_conversations
              where owner_id = any($1::uuid[])
            )`,
        [userIds],
      );
      await database.query(
        `delete from public.support_action_audit
         where actor_id = any($1::uuid[])
            or conversation_id in (
              select id from public.support_conversations
              where owner_id = any($1::uuid[])
            )
            or ticket_id in (select id from qa_support_tickets)`,
        [userIds],
      );
      await database.query(
        `delete from public.support_ticket_events
         where ticket_id in (select id from qa_support_tickets)
            or conversation_id in (
              select id from public.support_conversations
              where owner_id = any($1::uuid[])
            )`,
        [userIds],
      );
      await database.query(
        `delete from public.support_attachments
         where owner_id = any($1::uuid[])
            or conversation_id in (
              select id from public.support_conversations
              where owner_id = any($1::uuid[])
            )
            or ticket_id in (select id from qa_support_tickets)`,
        [userIds],
      );
      await database.query(
        `delete from public.support_messages
         where conversation_id in (
           select id from public.support_conversations
           where owner_id = any($1::uuid[])
         )`,
        [userIds],
      );
      await database.query(
        "delete from public.support_conversations where owner_id = any($1::uuid[])",
        [userIds],
      );
      await database.query(
        "delete from public.support_rate_limits where user_id = any($1::uuid[])",
        [userIds],
      );
      await database.query(
        "delete from public.support_user_preferences where user_id = any($1::uuid[])",
        [userIds],
      );
      await database.query(
        "delete from public.support_ticket_audit_events where ticket_id in (select id from qa_support_tickets)",
      );
      await database.query(
        "delete from public.support_backlog_alerts where ticket_id in (select id from qa_support_tickets)",
      );
      await database.query(
        `delete from public.support_internal_notes
         where ticket_id in (select id from qa_support_tickets)
            or author_id = any($1::uuid[])`,
        [userIds],
      );
      await database.query(
        `delete from public.support_ticket_appeals
         where original_ticket_id in (select id from qa_support_tickets)
            or appeal_ticket_id in (select id from qa_support_tickets)
            or requester_id = any($1::uuid[])`,
        [userIds],
      );
      await database.query(
        "delete from public.support_ticket_messages where ticket_id in (select id from qa_support_tickets)",
      );
      await database.query(
        "delete from public.support_tickets where id in (select id from qa_support_tickets)",
      );
      await database.query(
        "delete from public.poster_payment_restrictions where dispute_id in (select id from qa_legal_trust_disputes)",
      );
      await database.query(
        "delete from public.payment_dispute_appeals where dispute_id in (select id from qa_legal_trust_disputes)",
      );
      await database.query(
        "delete from public.payment_dispute_decisions where dispute_id in (select id from qa_legal_trust_disputes)",
      );
      await database.query(
        "delete from public.payment_dispute_timeline where dispute_id in (select id from qa_legal_trust_disputes)",
      );
      await database.query(
        "delete from public.payment_dispute_evidence where dispute_id in (select id from qa_legal_trust_disputes)",
      );
      await database.query(
        "delete from public.payment_dispute_statements where dispute_id in (select id from qa_legal_trust_disputes)",
      );
      await database.query(
        "delete from public.payment_dispute_assignments where dispute_id in (select id from qa_legal_trust_disputes)",
      );
      await database.query(
        "delete from public.payment_disputes where id in (select id from qa_legal_trust_disputes)",
      );
      await database.query(
        `delete from public.payment_confirmation_records
         where obligation_id in (
           select obligation.id from public.job_payment_obligations obligation
           where obligation.contract_id in (select id from qa_legal_trust_contracts)
         )`,
      );
      await database.query(
        "delete from public.completion_evidence_records where contract_id in (select id from qa_legal_trust_contracts)",
      );
      await database.query(
        "delete from public.job_completion_assertions where contract_id in (select id from qa_legal_trust_contracts)",
      );
      await database.query(
        "delete from public.job_execution_events where contract_id in (select id from qa_legal_trust_contracts)",
      );
      await database.query(
        "delete from public.job_execution_cancellations where contract_id in (select id from qa_legal_trust_contracts)",
      );
      await database.query(
        "delete from public.teen_abandonment_reports where contract_id in (select id from qa_legal_trust_contracts)",
      );
      await database.query(
        `delete from public.job_arrival_handshakes
         where application_id in (
           select application_id from public.job_contracts
           where id in (select id from qa_legal_trust_contracts)
         )`,
      );
      await database.query(
        `delete from private.stripe_payment_resolutions
         where contract_id in (select id from qa_legal_trust_contracts)`,
      );
      await database.query(
        `delete from private.stripe_saved_payment_consents
         where contract_id in (select id from qa_legal_trust_contracts)
            or adult_id = any($1::uuid[])`,
        [userIds],
      );
      await database.query(
        `delete from private.stripe_job_disputes
         where payment_intent_id in (
           select id from private.stripe_job_payment_intents
           where contract_id in (select id from qa_legal_trust_contracts)
         )`,
      );
      await database.query(
        `delete from private.stripe_job_refunds
         where payment_intent_id in (
           select id from private.stripe_job_payment_intents
           where contract_id in (select id from qa_legal_trust_contracts)
         )`,
      );
      await database.query(
        `delete from private.stripe_job_transfers
         where payment_intent_id in (
           select id from private.stripe_job_payment_intents
           where contract_id in (select id from qa_legal_trust_contracts)
         )`,
      );
      await database.query(
        `delete from private.stripe_job_payment_intents
         where contract_id in (select id from qa_legal_trust_contracts)`,
      );
      await database.query(
        `update public.job_payment_obligations
         set superseded_by_obligation_id = null
         where contract_id in (select id from qa_legal_trust_contracts)`,
      );
      await database.query(
        "delete from public.job_payment_obligations where contract_id in (select id from qa_legal_trust_contracts)",
      );
      await database.query(
        `update public.job_contract_change_requests
         set created_version_id = null
         where contract_id in (select id from qa_legal_trust_contracts)`,
      );
      await database.query(
        `update public.job_contract_versions
         set source_change_request_id = null
         where contract_id in (select id from qa_legal_trust_contracts)`,
      );
      await database.query(
        `delete from public.job_contract_change_acceptances
         where change_request_id in (
           select request.id from public.job_contract_change_requests request
           where request.contract_id in (select id from qa_legal_trust_contracts)
         )`,
      );
      await database.query(
        "delete from public.job_contract_change_requests where contract_id in (select id from qa_legal_trust_contracts)",
      );
      await database.query(
        "delete from public.job_contract_acceptances where contract_id in (select id from qa_legal_trust_contracts)",
      );
      await database.query(
        "update public.job_contracts set active_version_id = null where id in (select id from qa_legal_trust_contracts)",
      );
      await database.query(
        "delete from public.job_contract_versions where contract_id in (select id from qa_legal_trust_contracts)",
      );
      await database.query(
        "delete from public.job_contracts where id in (select id from qa_legal_trust_contracts)",
      );
      await database.query(
        `delete from private.stripe_payout_events
         where connected_account_id in (
           select id from private.stripe_connected_accounts
           where user_id = any($1::uuid[])
         )`,
        [userIds],
      );
      await database.query(
        `delete from private.stripe_job_transfers
         where connected_account_id in (
           select id from private.stripe_connected_accounts
           where user_id = any($1::uuid[])
         )`,
        [userIds],
      );
      await database.query(
        "delete from private.stripe_connected_accounts where user_id = any($1::uuid[])",
        [userIds],
      );
      await database.query(
        "delete from private.stripe_customers where user_id = any($1::uuid[])",
        [userIds],
      );
      await database.query(
        "delete from private.stripe_financial_role_assignments where user_id = any($1::uuid[])",
        [userIds],
      );
      await database.query(
        `delete from public.legal_acceptance_audit_events
         where user_id = any($1::uuid[])`,
        [userIds],
      );
      await database.query(
        `delete from public.legal_reacceptance_requirements
         where user_id = any($1::uuid[])`,
        [userIds],
      );
      await database.query("delete from public.legal_acceptances where user_id = any($1::uuid[])", [userIds]);
      await database.query("delete from public.legal_declines where user_id = any($1::uuid[])", [userIds]);
      await database.query(
        `delete from public.appearance_review_decisions
         where appearance_case_id in (
           select appearance.id from public.appearance_review_cases appearance
           where appearance.subject_user_id = any($1::uuid[])
         ) or reviewer_id = any($1::uuid[])`,
        [userIds],
      );
      await database.query(
        `delete from public.appearance_review_assignments
         where appearance_case_id in (
           select appearance.id from public.appearance_review_cases appearance
           where appearance.subject_user_id = any($1::uuid[])
         ) or reviewer_id = any($1::uuid[])`,
        [userIds],
      );
      await database.query("delete from public.appearance_review_cases where subject_user_id = any($1::uuid[])", [userIds]);
      await database.query(
        `delete from public.document_web_reuse_results
         where request_id in (
           select request.id from public.document_web_reuse_requests request
           where request.subject_user_id = any($1::uuid[])
         )`,
        [userIds],
      );
      await database.query("delete from public.document_web_reuse_requests where subject_user_id = any($1::uuid[])", [userIds]);
      await database.query(
        `delete from public.document_capture_quality_results
         where capture_session_id in (
           select session.id from public.document_capture_sessions session
           where session.subject_user_id = any($1::uuid[])
         )`,
        [userIds],
      );
      await database.query("delete from public.document_capture_sessions where subject_user_id = any($1::uuid[])", [userIds]);
      await database.query(
        `delete from public.live_presence_results
         where challenge_id in (
           select challenge.id from public.live_presence_challenges challenge
           where challenge.subject_user_id = any($1::uuid[])
         )`,
        [userIds],
      );
      await database.query("delete from public.live_presence_challenges where subject_user_id = any($1::uuid[])", [userIds]);
      await database.query("delete from public.team_access_audit_events where user_id = any($1::uuid[])", [userIds]);
      await database.query("delete from public.team_role_assignments where user_id = any($1::uuid[])", [userIds]);
      await database.query("delete from public.team_training_completions where user_id = any($1::uuid[])", [userIds]);
      await database.query("delete from public.team_confidentiality_acknowledgements where user_id = any($1::uuid[])", [userIds]);
      await database.query("delete from public.team_conflict_disclosures where user_id = any($1::uuid[])", [userIds]);
      await database.query("delete from public.team_device_compliance where user_id = any($1::uuid[])", [userIds]);
      for (const table of [
        "incident_actions",
        "incident_appeals",
        "incident_contact_attempts",
        "incident_evidence",
        "incident_law_enforcement_requests",
        "incident_outcomes",
        "incident_preservation_orders",
        "incident_timeline_events",
      ]) {
        await database.query(
          `delete from public.${table} where incident_id in (select id from qa_restricted_incidents)`,
        );
      }
      await database.query(
        "delete from public.safety_incidents where id in (select id from qa_restricted_incidents)",
      );
      // Incident cases now retain the originating safety report with ON DELETE
      // RESTRICT, matching the original reports path. Delete those reports only
      // after the case rows are gone so Auth cleanup can still remove posters.
      await database.query(
        `delete from public.safety_reports
         where reporter_id = any($1::uuid[])
            or reported_user_id = any($1::uuid[])`,
        [userIds],
      );
      await database.query(
        "delete from public.safety_cancellations where actor_id = any($1::uuid[])",
        [userIds],
      );
      await database.query(
        `delete from public.message_safety_evidence
         where sender_id = any($1::uuid[])
            or thread_id in (
              select thread.id
              from public.message_threads thread
              where thread.teen_id = any($1::uuid[])
                 or thread.adult_id = any($1::uuid[])
                 or thread.guardian_id = any($1::uuid[])
            )`,
        [userIds],
      );
      await database.query(
        `delete from public.conversations
         where legacy_thread_id in (
           select thread.id
           from public.message_threads thread
           where thread.teen_id = any($1::uuid[])
              or thread.adult_id = any($1::uuid[])
              or thread.guardian_id = any($1::uuid[])
         )`,
        [userIds],
      );
      await database.query(
        `delete from public.message_threads
         where teen_id = any($1::uuid[])
            or adult_id = any($1::uuid[])
            or guardian_id = any($1::uuid[])`,
        [userIds],
      );
      await database.query(
        "delete from public.messages where sender_id = any($1::uuid[])",
        [userIds],
      );
      // Delete the QA-created marketplace fixture before deleting its poster
      // auth user. Auth's FK action sets jobs.poster_id to NULL, which is
      // correctly rejected by the production identity trigger. Scope every
      // cleanup below to explicitly marked QA jobs owned by these fixture IDs.
      await database.query(`
        create temporary table qa_fixture_jobs (
          id uuid primary key
        ) on commit drop
      `);
      await database.query(
        `insert into qa_fixture_jobs (id)
         select job.id
         from public.jobs job
         where job.poster_id = any($1::uuid[])
           and job.is_test is true
           and job.created_by_qa is true`,
        [userIds],
      );
      await database.query(
        `delete from public.conversations
         where job_id in (select id from qa_fixture_jobs)`,
      );
      await database.query(
        "delete from public.reviews where job_id in (select id from qa_fixture_jobs)",
      );
      await database.query(
        "delete from public.job_assignments where job_id in (select id from qa_fixture_jobs)",
      );
      await database.query(
        "delete from public.applications where job_id in (select id from qa_fixture_jobs)",
      );
      await database.query(
        "delete from public.jobs where id in (select id from qa_fixture_jobs)",
      );
      await database.query("commit");
    } catch (error) {
      await database.query("rollback").catch(() => {});
      throw error;
    }
  });
}

async function withRateLimitRetry(operation, description, fn) {
  let lastError;
  for (let attempt = 1; attempt <= 6; attempt += 1) {
    try {
      return await fn();
    } catch (error) {
      lastError = error;
      const message = error?.message ?? String(error ?? "unknown");
      const isRateLimit =
        message.includes("rate limit") ||
        message.includes("429") ||
        message.includes("too many requests");
      if (!isRateLimit || attempt >= 6) {
        throw error;
      }
      const delayMs = 1000 * attempt;
      console.warn(`[${operation}] ${description} rate-limited; retrying in ${delayMs}ms (attempt ${attempt}/5)`);
      await new Promise((resolve) => setTimeout(resolve, delayMs));
    }
  }
  throw lastError;
}

export async function withQaUsers(scope, definitions, run) {
  const suffix = `${Date.now().toString(36)}-${randomBytes(4).toString("hex")}`;
  const password = randomBytes(30).toString("base64url");
  const created = [];
  const users = {};

  try {
    for (const definition of definitions) {
      const email = `qa-feature-${definition.key}-${suffix}@mort.test`;
      const { data, error } = await withRateLimitRetry(
        scope,
        `creating QA user ${definition.key}`,
        async () => {
          const result = await serviceClient.auth.admin.createUser({
            email,
            password,
            email_confirm: true,
            user_metadata: { display_name: `QA ${definition.key}` },
          });
          if (result.error || !result.data.user) {
            throw new Error(`Could not create ${definition.key} QA user: ${result.error?.message}`);
          }
          return result;
        },
      );
      if (error || !data.user) {
        throw new Error(`Could not create ${definition.key} QA user: ${error?.message}`);
      }
      created.push({ id: data.user.id, role: definition.role });
      users[definition.key] = {
        id: data.user.id,
        email,
        password,
        role: definition.role,
        isTest: definition.isTest !== false,
      };
    }

    const database = createDatabaseClient();
    database.on("error", () => {});
    await database.connect();
    try {
      await database.query("begin");
      await database.query("select set_config('mort.internal_update', 'true', true)");
      await database.query(
        "select set_config('mort.onboarding_completion', 'true', true)",
      );
      for (const definition of definitions) {
        const user = users[definition.key];
        const teen = definition.role === "teen";
        const marketplaceRole = definition.role === "teen" || definition.role === "adult" || definition.identityVerified === true;
        const identityStatus = definition.identityStatus ?? (definition.identityVerified === false ? "unverified" : "verified");
        const identityVerified = marketplaceRole && identityStatus === "verified";
        await database.query(
          `
            update public.profiles
            set role = $2::public.user_role,
                display_name = $3,
                username = $4,
                dob = $5::date,
                city = 'Indianapolis',
                state = 'IN',
                onboarding_completed = ($5::date is not null),
                account_status = 'active',
                verification_status = $6::public.verification_status,
                payment_preference = 'cash',
                guardian_setup_status = case when $2 = 'teen' then 'skipped' else guardian_setup_status end,
                is_test_account = $7,
                updated_at = now()
            where id = $1
          `,
          [
            user.id,
            definition.role,
            `QA ${definition.key}`,
            `qa_${definition.key}_${suffix.replaceAll("-", "_")}`.slice(0, 40),
            // Fresh-account journeys start without a DOB; DOB is immutable once set.
            definition.withoutDob ? null : teen ? "2011-01-15" : "1990-01-15",
            identityVerified ? "approved" : "not_started",
            user.isTest,
          ],
        );
        if (definition.role === "teen") {
          await database.query(
            `
              insert into public.teen_profiles (
                user_id, guardian_approval_required, paused_by_guardian
              ) values ($1, false, false)
              on conflict (user_id) do update
              set guardian_approval_required = false,
                  paused_by_guardian = false,
                  pause_reason = null
            `,
            [user.id],
          );
        } else if (definition.role === "adult") {
          await database.query(
            "insert into public.adult_profiles (user_id) values ($1) on conflict (user_id) do nothing",
            [user.id],
          );
        } else if (definition.role === "guardian") {
          await database.query(
            "insert into public.guardian_profiles (user_id) values ($1) on conflict (user_id) do nothing",
            [user.id],
          );
        } else if (definition.role === "admin") {
          await database.query(
            `insert into private.user_roles (user_id, role, granted_by)
             select $1, 'admin'::public.mort_role, $1
             where not exists (
               select 1 from private.user_roles
               where user_id = $1 and role = 'admin'::public.mort_role
             )`,
            [user.id],
          );
        }
        if (definition.seedVerifiedAgeCase === true) {
          // This synthetic case represents a teen whose age check was already
          // completed. It is used only by the isolated local application-
          // isolation regression; never seed verified age status into hosted
          // QA or production from this generic fixture helper.
          if (!localQa) {
            throw new Error(
              "Verified age-case fixtures are permitted only on the isolated local QA database.",
            );
          }
          if (!teen || !identityVerified) {
            throw new Error(
              "A verified age-case fixture requires an identity-verified teen account.",
            );
          }
          await database.query(
            `
              insert into public.verification_cases (
                user_id, verification_type, status, provider,
                provider_reference, submitted_at, reviewed_at, expires_at,
                reviewer_note
              ) values (
                $1, 'age', 'verified'::public.mort_verification_status,
                'mort_isolated_qa', 'fixture-' || gen_random_uuid()::text,
                now(), now(), now() + interval '30 days',
                'Synthetic verified age case for isolated local QA only; no real evidence or verification is represented.'
              )
            `,
            [user.id],
          );
        }

        if (marketplaceRole && identityStatus !== "unverified") {
          await database.query(
            `
              insert into public.identity_verifications (
                user_id, account_role, evidence_route, provider,
                provider_reference, environment, decision_source, status,
                verification_level, age_band, identity_match_result,
                liveness_result, email_verification_result,
                address_validation_result, enhanced_screening_status,
                submitted_at, reviewed_at, verified_at, expires_at, risk_flags
              ) values (
                $1, $2::public.user_role, 'legacy_approved_record',
                'mort_isolated_qa', 'qa-' || gen_random_uuid()::text,
                'sandbox', 'sandbox_simulation', $3::public.identity_verification_state,
                $4, $5, $6, $7, 'verified', $8, 'not_enabled',
                now(), case when $3 in ('verified', 'verification_rejected', 'verification_suspended') then now() else null end,
                case when $3 = 'verified' then now() else null end,
                case when $3 = 'verified' then now() + interval '30 days'
                     when $3 = 'verification_expired' then now() - interval '1 minute'
                     else null end,
                jsonb_build_object(
                  'isolated_qa', true,
                  'scope', $9::text,
                  'documents_collected', false,
                  'production_eligible', false
                )
              )
            `,
            [
              user.id,
              definition.role,
              identityStatus,
              identityVerified ? (teen ? 2 : 3) : 0,
              teen ? "teen_13_17" : "adult_18_plus",
              identityVerified ? "matched" : "not_checked",
              identityVerified ? "passed" : "not_checked",
              identityVerified && !teen ? "validated_private" : "not_required",
              scope,
            ],
          );
        }
      }
      await database.query("commit");
    } catch (error) {
      await database.query("rollback").catch(() => {});
      throw error;
    } finally {
      await database.end();
    }

    for (const definition of definitions) {
      const client = createClient(supabaseUrl, anonKey, {
        auth: { persistSession: false, autoRefreshToken: false },
      });
      let data;
      let error;
      for (let attempt = 1; attempt <= 6; attempt += 1) {
        const response = await withRateLimitRetry(
          scope,
          `signing in QA user ${definition.key}`,
          async () => client.auth.signInWithPassword({
            email: users[definition.key].email,
            password,
          }),
        );
        data = response.data;
        error = response.error;
        if (!error && data.user?.id === users[definition.key].id) break;
        if (attempt < 6) {
          await new Promise((resolve) => setTimeout(resolve, attempt * 500));
        }
      }
      if (error || data.user?.id !== users[definition.key].id) {
        throw new Error(`Could not sign in ${definition.key} QA user: ${error?.message}`);
      }
      users[definition.key].client = client;
    }

    qaLog(scope, `created and authenticated ${definitions.length} isolated QA users`);
    await run(users);
  } finally {
    if (created.length > 0) {
      try {
        await cleanupQaRestrictedData(created.map((user) => user.id));
      } catch (error) {
        console.error(`[${scope}] restricted cleanup warning: ${error.message}`);
      }
    }
    const cleanupOrder = [...created].sort((left, right) => {
      // Delete posters before teen applicants. Account deletion closes the
      // poster's unfinished applications, and that transition must run while
      // the applicant still has valid marketplace identity. Deleting teens
      // first removes that identity and makes the production trigger reject
      // the adult closeout with applicant_verification_required.
      const priority = { adult: 0, guardian: 1, teen: 2, admin: 3 };
      return (priority[left.role] ?? 9) - (priority[right.role] ?? 9);
    });
    for (const user of cleanupOrder) {
      let deleteError = null;
      for (let attempt = 1; attempt <= 6; attempt += 1) {
        const { error } = await serviceClient.auth.admin.deleteUser(user.id, false);
        deleteError = error;
        if (
          !error ||
          error.code === "user_not_found" ||
          error.message === "User not found"
        ) {
          deleteError = null;
          break;
        }
        if (attempt < 6) {
          await new Promise((resolve) => setTimeout(resolve, 250 * attempt));
        }
      }

      if (deleteError && localQa) {
        const database = createDatabaseClient();
        database.on("error", () => {});
        try {
          await database.connect();
          const result = await database.query(
            "delete from auth.users where id = $1::uuid returning id",
            [user.id],
          );
          if (result.rowCount > 0) {
            qaLog(scope, "removed one local-only QA auth fixture through the local database fallback");
            deleteError = null;
          }
        } finally {
          await database.end().catch(() => {});
        }
      }

      if (deleteError) {
        const code = typeof deleteError.code === "string" ? deleteError.code : "unknown";
        const message = typeof deleteError.message === "string"
          ? deleteError.message
          : "unknown cleanup failure";
        throw new Error(`QA auth cleanup failed (${code}): ${message}`);
      }
    }
    if (created.length > 0) {
      qaLog(scope, "removed only the QA users created by this run");
    }
  }
}

export async function saveJob(client, overrides = {}, publish = true) {
  const clientRequestId = overrides.client_request_id ?? randomUUID();
  const payload = {
    title: "QA Feature Library Organizing",
    summary: "Organize labeled books at a staffed public library.",
    description:
      "Sort labeled books onto marked shelves during daytime hours with an adult staff member present.",
    category: "organization",
    estimated_duration_minutes: 90,
    workers_needed: 1,
    experience_level: "any",
    skills_needed: ["organization"],
    equipment_provided: "Labels and cart",
    equipment_worker_brings: "Closed-toe shoes",
    physical_requirements: ["standing"],
    proof_expected: false,
    special_instructions: "Check in with the front desk on arrival.",
    schedule_type: "flexible",
    starts_at: null,
    ends_at: null,
    deadline_at: null,
    recurring: false,
    recurrence_rule: null,
    timezone: "America/Indianapolis",
    urgency: "normal",
    location_text: "Downtown library area",
    city: "Indianapolis",
    state: "IN",
    neighborhood: "Downtown",
    zip_code: "46204",
    travel_radius_miles: 5,
    work_environment: "indoor",
    location_type: "public",
    adult_job_amount_cents: 1800,
    payment_type: "fixed",
    payment_method: "cash",
    payment_timing: "after_completion",
    tip_allowed: false,
    teen_min_age: 13,
    teen_max_age: 17,
    adult_supervision_present: true,
    verification_requirement: "none",
    requires_guardian_approval: false,
    safety_notes: "Stay in public staff areas.",
    ...overrides,
  };
  delete payload.client_request_id;
  delete payload.job_id;
  delete payload.skipSafetyReview;

  const { data, error } = await client.rpc("save_job_draft_or_publish", {
    p_job_id: overrides.job_id ?? null,
    p_client_request_id: clientRequestId,
    p_payload: payload,
    p_publish: publish,
  });
  if (error) throw new Error(`save_job_draft_or_publish failed: ${error.message}`);
  let result = data;
  // Publishing is review-first (matches production): a published job lands in
  // pending_review until staff approve it. Unless a test opts out, stand in
  // for the staff safety review so marketplace journeys can continue. Jobs the
  // closed-pilot evaluator sent to manual review or blocked stay pending.
  if (publish && data?.ok === true && overrides.skipSafetyReview !== true) {
    const jobId = data?.job?.id;
    if (jobId && data?.job?.status === "pending_review") {
      const approved = await approveJobSafetyReview(jobId);
      if (approved) {
        result = {
          ...data,
          job: { ...data.job, ...approved },
          publication_state: approved.status === "open" && approved.applications_open ? "open" : data.publication_state,
        };
      }
    }
  }
  return { result, clientRequestId, payload };
}

// QA stand-in for public.review_job_safety (staff-only RPC). Runs as the
// database owner in one transaction and only touches pending_review jobs that
// are not held by the closed-pilot evaluator.
export async function approveJobSafetyReview(jobId) {
  return withDatabase(async (database) => {
    await database.query("begin");
    try {
      await database.query("select set_config('mort.internal_update', 'true', true)");
      const { rows } = await database.query(
        `
          update public.jobs
          set safety_review_status = 'approved',
              status = 'open',
              applications_open = true,
              updated_at = now()
          where id = $1
            and status = 'pending_review'
            and coalesce(to_jsonb(jobs)->>'pilot_review_status', 'eligible')
                not in ('manual_review_required', 'blocked')
          returning to_jsonb(jobs) as job
        `,
        [jobId],
      );
      await database.query("commit");
      return rows[0]?.job ?? null;
    } catch (error) {
      await database.query("rollback").catch(() => {});
      throw error;
    }
  });
}

export async function manageJob(
  client,
  {
    jobId,
    action,
    reason = null,
    clientRequestId = randomUUID(),
    expectedUpdatedAt = null,
  },
) {
  return client.rpc("manage_job_v2", {
    p_job_id: jobId,
    p_action: action,
    p_reason: reason,
    p_client_request_id: clientRequestId,
    p_expected_updated_at: expectedUpdatedAt,
  });
}

export async function updateApplicationStatus(
  client,
  {
    applicationId,
    action,
    clientRequestId = randomUUID(),
    expectedUpdatedAt = null,
  },
) {
  // update_my_job_application_status_v3 is the production RPC name. The
  // generic local migration chain provides a delegating shim with the same
  // signature that forwards to update_application_status_v3, the
  // applications-based ownership-checked engine, after its own participation
  // pre-check. The QA suite logs the raw RPC response for every call so an
  // isolation regression distinguishes a real authorization leak (ok: true)
  // from an envelope or contract error.
  const response = await client.rpc("update_my_job_application_status_v3", {
    p_application_id: applicationId,
    p_action: action,
    p_client_request_id: clientRequestId,
    p_expected_updated_at: expectedUpdatedAt,
  });
  qaDiag("update_my_job_application_status_v3", {
    rpc: "update_my_job_application_status_v3",
    application_id: applicationId,
    action,
    raw_response: response.error ? { error: response.error.message } : response.data,
  });
  return response;
}

export async function confirmSafetyAgreement(teenClient, adultClient, applicationId) {
  const agreement = await teenClient
    .from("job_safety_agreements")
    .select("agreement_version")
    .eq("application_id", applicationId)
    .single();
  if (agreement.error || !agreement.data) {
    throw new Error(`Could not load mutual Safety Agreement: ${agreement.error?.message}`);
  }

  const teenConfirmation = await teenClient.rpc("confirm_job_safety_agreement", {
    p_application_id: applicationId,
    p_agreement_version: agreement.data.agreement_version,
  });
  if (teenConfirmation.error || teenConfirmation.data?.ok !== true) {
    throw new Error(
      `Teen Safety Agreement confirmation failed: ${teenConfirmation.error?.message ?? teenConfirmation.data?.code}`,
    );
  }

  const adultConfirmation = await adultClient.rpc("confirm_job_safety_agreement", {
    p_application_id: applicationId,
    p_agreement_version: agreement.data.agreement_version,
  });
  if (
    adultConfirmation.error ||
    adultConfirmation.data?.ok !== true ||
    adultConfirmation.data?.status !== "confirmed"
  ) {
    throw new Error(
      `Adult Safety Agreement confirmation failed: ${adultConfirmation.error?.message ?? adultConfirmation.data?.code}`,
    );
  }
  return adultConfirmation.data;
}
