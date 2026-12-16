#!/usr/bin/env bash
# MORT owner setup wizard — walks the account owner through the steps only
# they can perform (credentials, custody, approvals). Nothing here enables
# production payments, the production support chatbot, or verification
# intake. Secrets are read silently, written only to 0600 temp files that are
# shredded on exit, and never echoed or passed on the command line.
#
# Usage:  bash scripts/owner/mort-owner-setup-wizard.sh
# Needs:  gh (logged in as a repo admin), supabase CLI (logged in), openssl.
set -euo pipefail

REPO="mortapp/Mort"
PROD_REF="jxbnrkasktbhtiujkhay"
TEST_REF="ckcxakhxqlkhppsxxjhv"
TEST_WEBHOOK_URL="https://${TEST_REF}.supabase.co/functions/v1/stripe-webhook"

TMPDIR_WIZ="$(mktemp -d)"
chmod 700 "$TMPDIR_WIZ"
cleanup() { find "$TMPDIR_WIZ" -type f -exec shred -u {} + 2>/dev/null || rm -rf "$TMPDIR_WIZ"; rm -rf "$TMPDIR_WIZ"; }
trap cleanup EXIT

bold() { printf '\n\033[1m%s\033[0m\n' "$*"; }
note() { printf '  %s\n' "$*"; }
pause() { read -r -p "  Press Enter when done (or type 'skip'): " _ans; [ "${_ans:-}" != "skip" ]; }
ask_yes() { read -r -p "  $1 [y/N]: " _a; [[ "${_a:-}" =~ ^[Yy]$ ]]; }
read_secret() { # $1 prompt, $2 required prefix ('' for none) -> stdout
  local v
  while true; do
    read -r -s -p "  $1: " v; echo >&2
    if [ -z "$v" ]; then echo "  (empty — try again)" >&2; continue; fi
    if [ -n "$2" ] && [[ "$v" != "$2"* ]]; then echo "  Value must start with '$2'. Try again." >&2; continue; fi
    printf '%s' "$v"; return
  done
}
gh_secret() { # $1 name, $2 value, $3 optional env
  if [ -n "${3:-}" ]; then printf '%s' "$2" | gh secret set "$1" --repo "$REPO" --env "$3"
  else printf '%s' "$2" | gh secret set "$1" --repo "$REPO"; fi
  note "set GitHub secret $1${3:+ (env $3)}"
}

for bin in gh supabase openssl; do
  command -v "$bin" >/dev/null || { echo "Missing $bin. Install it and re-run."; exit 1; }
done

bold "MORT owner setup wizard"
note "Each section can be skipped and re-run later. Production payments stay OFF."

# ---------------------------------------------------------------------------
bold "1/6  Stripe SANDBOX webhook destinations (Stripe Dashboard, Test mode)"
note "In Stripe → Developers → Webhooks (Test mode), create TWO destinations,"
note "both pointing to: $TEST_WEBHOOK_URL"
note "  a) 'Your account' events (payment_intent.*, charge.*, refund.*, transfer.*)"
note "  b) 'Connected accounts' events (account.updated, payout.*, capability.updated)"
note "Copy each destination's signing secret (whsec_...)."
pause || note "skipped"

bold "2/6  Stripe sandbox secrets → QA Supabase project $TEST_REF"
if ask_yes "Install Stripe TEST keys on the QA project now?"; then
  sk="$(read_secret 'Stripe TEST secret key' 'sk_test_')"
  pk="$(read_secret 'Stripe TEST publishable key' 'pk_test_')"
  wh="$(read_secret "Signing secret for destination (a) 'Your account'" 'whsec_')"
  whc="$(read_secret "Signing secret for destination (b) 'Connected accounts'" 'whsec_')"
  ops="$(openssl rand -hex 32)"
  envf="$TMPDIR_WIZ/stripe.env"; umask 077
  {
    echo "MORT_STRIPE_MODE=sandbox"
    echo "STRIPE_TEST_SECRET_KEY=$sk"
    echo "STRIPE_TEST_PUBLISHABLE_KEY=$pk"
    echo "STRIPE_TEST_WEBHOOK_SECRET=$wh"
    echo "STRIPE_TEST_CONNECT_WEBHOOK_SECRET=$whc"
    echo "MORT_STRIPE_OPERATIONS_SECRET=$ops"
  } > "$envf"
  [ "$TEST_REF" != "$PROD_REF" ] || { echo "Refusing: test ref equals production."; exit 1; }
  supabase secrets set --project-ref "$TEST_REF" --env-file "$envf"
  unset sk pk wh whc ops
  note "The CI provider gate reads these from the QA project via QA_SUPABASE_ACCESS_TOKEN."
  note "Probe (expect HTTP 400/401 'signature', NOT 503 'not_configured'):"
  curl -s -o /dev/null -w '  stripe-webhook -> HTTP %{http_code}\n' -X POST "$TEST_WEBHOOK_URL" -H 'content-type: application/json' -d '{}' || true
  bold "   Sandbox provider QA approval (QA project only)"
  note "In the Supabase dashboard for project $TEST_REF → SQL editor, run:"
  cat <<'SQL'
    update private.stripe_runtime_controls
       set sandbox_provider_qa_approved = true
     where singleton
       and mode = 'sandbox'
       and stripe_live_mode_enabled = false
       and live_owner_approved = false
    returning mode, sandbox_provider_qa_approved;
SQL
  note "Never run this on production ($PROD_REF)."
  pause || true
fi

# ---------------------------------------------------------------------------
bold "3/6  GitHub QA reviewer accounts (CI secrets)"
note "Dedicated closed-test reviewer accounts on the QA project (not real users)."
if ask_yes "Set QA_PLAY_REVIEW_* secrets now?"; then
  for n in TEEN ADULT; do
    read -r -p "  QA $n reviewer email: " em
    pw="$(read_secret "QA $n reviewer password" '')"
    gh_secret "QA_PLAY_REVIEW_${n}_EMAIL" "$em"
    gh_secret "QA_PLAY_REVIEW_${n}_PASSWORD" "$pw"
    unset pw
  done
fi

# ---------------------------------------------------------------------------
bold "4/6  Backup custody (environment: backend-operations)"
if ask_yes "Generate the dedicated backup encryption key (MORT_BACKUP_ENCRYPTION_KEY)?"; then
  key="$(openssl rand -base64 32)"
  note "Store this key in your password manager NOW, labelled"
  note "'MORT backup encryption key (AES-256-GCM)'. Without it, backups cannot be restored."
  read -r -p "  Press Enter to reveal it once…" _
  printf '\n    %s\n\n' "$key"
  read -r -p "  Type 'stored' after saving it in the password manager: " ok
  if [ "$ok" = "stored" ]; then
    gh_secret MORT_BACKUP_ENCRYPTION_KEY "$key" backend-operations
  else
    note "Not stored; skipped. Re-run this step."
  fi
  unset key; clear || true
fi
if ask_yes "Add the PRODUCTION service-role key for Storage byte backups?"; then
  note "Supabase dashboard → project $PROD_REF → Settings → API keys → service_role."
  srk="$(read_secret 'Production service_role key' '')"
  gh_secret SUPABASE_SERVICE_ROLE_KEY "$srk" backend-operations
  unset srk
fi
if ask_yes "Require your approval before backend-operations jobs run?"; then
  note "Every scheduled backup/DR run will then wait for your click in GitHub."
  read -r -p "  Your GitHub username: " login
  uid="$(gh api "users/$login" -q .id)"
  gh api -X PUT "repos/$REPO/environments/backend-operations" \
    -F "reviewers[][type]=User" -F "reviewers[][id]=$uid" -F prevent_self_review=false >/dev/null
  note "reviewer $login added to backend-operations"
fi

# ---------------------------------------------------------------------------
bold "5/6  Crash monitoring (Sentry)"
note "Follow docs/MORT_SENTRY_OWNER_SETUP.md to create the project and alert rule."
note "For signed Android builds export the public DSN before building:"
note "    export MORT_SENTRY_DSN='https://<key>@<org>.ingest.sentry.io/<project>'"
note "For iOS put SENTRY_DSN in the secure --dart-define-from-file JSON."
note "The build now refuses to produce a production artifact without it."
pause || true

# ---------------------------------------------------------------------------
bold "6/6  Run the verification workflows"
cat <<EOF
  gh workflow run mort-ci.yml --repo $REPO --ref ops/production-readiness-2026-12-12
  gh workflow run mort-backup-metadata.yml --repo $REPO -f include_feature_data=true
  # after the backup succeeds, restore it (use that run's id):
  gh workflow run mort-production-restore-drill.yml --repo $REPO -f backup_run_id=<RUN_ID>
  gh workflow run mort-production-full-dr-drill.yml --repo $REPO
EOF
bold "Done. Nothing in production payments, chatbot, or verification intake was changed."
