#!/usr/bin/env bash
# Build a LOCAL replica of the MORT production database (catalog parity with
# jxbnrkasktbhtiujkhay as of 2026-11-16), prove parity, replay later applied
# production migrations, optionally apply pending approvals, and run fresh-user journeys plus
# adversarial authorization tests through the public Supabase APIs.
#
# Never points at a hosted project. Requires Docker + Supabase CLI >= 2.122.
#
#   scripts/qa/replica/build-and-test.sh            # parity + pending migrations + tests
#   PRE_FIX=1 scripts/qa/replica/build-and-test.sh  # parity + tests WITHOUT pending migrations
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
REC="$ROOT/supabase/production-baseline-recovery"
PROJ="$ROOT/supabase/production-replica"
OUT="${REPLICA_OUT:-$ROOT/.replica-out}"
UNRESOLVED_FILE="$ROOT/supabase/production-baseline-migrations/UNRESOLVED_PRODUCTION_MIGRATIONS.txt"
mkdir -p "$OUT"
if [ -f "$UNRESOLVED_FILE" ]; then
  cp "$UNRESOLVED_FILE" "$OUT/unresolved-production-migrations.txt"
  if grep -Eq '^[[:space:]]*[^#[:space:]]' "$UNRESOLVED_FILE"; then
    echo "WARNING: production migration source manifest is incomplete; replica results cannot certify full production parity."
  fi
fi

cd "$PROJ"
supabase stop --no-backup >/dev/null 2>&1 || true
supabase start -x studio,imgproxy,logflare,vector,supavisor,edge-runtime,postgres-meta,inbucket >"$OUT/start.log" 2>&1
supabase status -o env 2>/dev/null | sed 's/^/export /' >"$OUT/replica.env"
# shellcheck disable=SC1091
. "$OUT/replica.env"
DB="supabase_db_mort-production-replica"

psqlf() { docker cp "$1" "$DB:/tmp/in.sql" && docker exec "$DB" psql -U postgres -v ON_ERROR_STOP=1 -q ${2:-} -f /tmp/in.sql >>"$OUT/build.log" 2>&1 || { echo "FAILED applying $1"; tail -20 "$OUT/build.log"; exit 1; }; }

echo "== baseline schema (2026-11-12 pg_dump)"; psqlf "$REC/production-baseline-2026-11-12.sql"
echo "== storage buckets + policies";          psqlf "$REC/storage-policies-2026-11-12.sql"
echo "== production ledger 2026-11-13..15 (exact statements)"
for f in $(ls "$REC/ledger-2026-11-13-to-2026-11-15" | sort); do psqlf "$REC/ledger-2026-11-13-to-2026-11-15/$f" -1; done
echo "== production privileges";               psqlf "$REC/production-acl-2026-11-16.sql" -1
echo "== production config rows (no Stripe rows)"; psqlf "$REC/production-config-rows-2026-11-16.sql" -1
echo "== MORT triggers on auth.users";         psqlf "$REC/auth-triggers-2026-11-16.sql" -1

echo "== catalog fingerprint vs production"
docker cp "$ROOT/scripts/qa/replica/fingerprint.sql" "$DB:/tmp/fp.sql"
docker exec "$DB" psql -U postgres -At -F' ' -f /tmp/fp.sql >"$OUT/replica-fingerprint.txt"
docker cp "$ROOT/scripts/qa/replica/function-manifest.sql" "$DB:/tmp/function-manifest.sql"
docker exec "$DB" psql -U postgres -At -f /tmp/function-manifest.sql >"$OUT/function-manifest.txt"
if ! diff -u "$ROOT/scripts/qa/replica/production-fingerprint-2026-11-16.txt" "$OUT/replica-fingerprint.txt"; then
  echo "Replica does not match the recorded production fingerprint"; exit 1
fi
echo "parity: identical"

echo "== replay production-applied and pending migrations in version order"
{
  cat "$ROOT/supabase/production-baseline-migrations/APPLIED_PRODUCTION_MIGRATIONS.txt"
  if [ "${PRE_FIX:-0}" != "1" ]; then
    cat "$ROOT/supabase/production-baseline-migrations/PENDING_PRODUCTION_APPROVAL.txt"
  fi
} | sed '/^[[:space:]]*#/d; /^[[:space:]]*$/d' | sort -u >"$OUT/replay-migrations.txt"

while read -r m; do
  echo "== replay migration: $m"
  MIGRATION="$ROOT/supabase/production-baseline-migrations/$m"
  if [ ! -f "$MIGRATION" ]; then
    MIGRATION="$ROOT/supabase/migrations/$m"
  fi
  if [ ! -f "$MIGRATION" ]; then
    echo "Missing migration source: $m"; exit 1
  fi
  psqlf "$MIGRATION"
done <"$OUT/replay-migrations.txt"

# Keep the production-baseline message scanner's Unicode/obfuscation contract
# executable in the isolated replica. psql returns zero for TAP "not ok" rows,
# so inspect the TAP stream explicitly instead of trusting the process status.
echo "== message safety Unicode/obfuscation pgTAP (local replica only)"
docker cp "$ROOT/supabase/production-baseline-tests/message_safety_normalization.test.sql" "$DB:/tmp/message_safety_normalization.test.sql"
if ! docker exec "$DB" psql -U postgres -v ON_ERROR_STOP=1 -X -q -A -t \
  -f /tmp/message_safety_normalization.test.sql >"$OUT/message-safety-normalization.tap" 2>&1; then
  cat "$OUT/message-safety-normalization.tap"
  echo "Message safety normalization pgTAP execution failed."
  exit 1
fi
cat "$OUT/message-safety-normalization.tap"
if grep -Eq '^(not ok |Bail out!|# Looks like you failed)' "$OUT/message-safety-normalization.tap"; then
  echo "Message safety normalization pgTAP reported failing assertions."
  exit 1
fi
if ! grep -q '^1\.\.15
cleanup() { [ -n "$GUARD_PID" ] && kill "$GUARD_PID" 2>/dev/null || true; }
trap cleanup EXIT
if [ "${PRE_FIX:-0}" != "1" ] && grep -q server_enforced_password_attestation "$ROOT/supabase/production-baseline-migrations/PENDING_PRODUCTION_APPROVAL.txt"; then
  echo "== password-guard: replica Vault secret + local function"
  MORT_PASSWORD_ATTESTATION_SECRET="$(openssl rand -hex 32)"; export MORT_PASSWORD_ATTESTATION_SECRET
  docker exec "$DB" psql -U postgres -v ON_ERROR_STOP=1 -qAt -c \
    "select vault.create_secret('$MORT_PASSWORD_ATTESTATION_SECRET', 'mort_password_attestation_secret', 'replica test secret')" >>"$OUT/build.log"
  export PASSWORD_GUARD_PORT=55399 PASSWORD_GUARD_URL="http://127.0.0.1:55399/password-guard"
  if curl -s -o /dev/null "http://127.0.0.1:55399/"; then echo "port 55399 already in use (stale password-guard?)"; exit 1; fi
  deno run --no-config --node-modules-dir=none --allow-net --allow-env "$ROOT/scripts/qa/replica/password-guard-serve.ts" >"$OUT/password-guard.log" 2>&1 &
  GUARD_PID=$!
  for _ in $(seq 1 60); do grep -q "password-guard on" "$OUT/password-guard.log" && break; kill -0 "$GUARD_PID" 2>/dev/null || { cat "$OUT/password-guard.log"; exit 1; }; sleep 0.5; done
  RUN_PASSWORD=1
fi

cd "$ROOT"
export ACTORS_OUT="$OUT/actors.json" JOURNEY_RESULTS="$OUT/journeys.json" AUTHZ_RESULTS="$OUT/authz.json"
set +e
node scripts/qa/replica/journeys.mjs | tee "$OUT/journeys.log"; J=${PIPESTATUS[0]}
# The adversarial Storage/RPC suite requires identities emitted by the normal
# signup/onboarding journeys. If the journey aborts before writing that fixture,
# skip the dependent suite instead of producing a misleading ENOENT stack trace.
if [ ! -s "$ACTORS_OUT" ]; then
  echo "authz: SKIPPED because journeys did not produce actor fixtures (journey exit $J)"
  exit 1
fi
node scripts/qa/replica/authz.mjs | tee "$OUT/authz.log"; A=${PIPESTATUS[0]}
P=0
if [ "${RUN_PASSWORD:-0}" = "1" ]; then
  PASSWORD_RESULTS="$OUT/password.json" node scripts/qa/replica/password.mjs | tee "$OUT/password.log"; P=${PIPESTATUS[0]}
  docker logs supabase_auth_mort-production-replica 2>&1 | grep -o 'MORT_PASSWORD_ATTESTATION_[A-Z]*' | sort | uniq -c >"$OUT/auth-attestation-rejections.txt" || true
  echo "database rejections recorded by Auth:"; cat "$OUT/auth-attestation-rejections.txt"
fi
set -e
node -e '
const j=require(process.argv[1]), a=require(process.argv[2]);
const f=[...j,...a].filter(r=>!r.pass);
console.log(`journeys ${j.length-j.filter(r=>!r.pass).length}/${j.length}, authz ${a.length-a.filter(r=>!r.pass).length}/${a.length}`);
process.exit(f.length?1:0);' "$OUT/journeys.json" "$OUT/authz.json"
if [ "$J" != 0 ] || [ "$A" != 0 ] || [ "$P" != 0 ]; then
  exit 1
fi
if [ -f "$OUT/unresolved-production-migrations.txt" ] && grep -Eq '^[[:space:]]*[^#[:space:]]' "$OUT/unresolved-production-migrations.txt"; then
  echo "Replica functional tests passed on a partial replay, but acceptance is blocked by unresolved production migration sources."
  exit 1
fi
 "$OUT/message-safety-normalization.tap"; then
  echo "Message safety normalization pgTAP did not report all 15 planned assertions."
  exit 1
fi

GUARD_PID=""
cleanup() { [ -n "$GUARD_PID" ] && kill "$GUARD_PID" 2>/dev/null || true; }
trap cleanup EXIT
if [ "${PRE_FIX:-0}" != "1" ] && grep -q server_enforced_password_attestation "$ROOT/supabase/production-baseline-migrations/PENDING_PRODUCTION_APPROVAL.txt"; then
  echo "== password-guard: replica Vault secret + local function"
  MORT_PASSWORD_ATTESTATION_SECRET="$(openssl rand -hex 32)"; export MORT_PASSWORD_ATTESTATION_SECRET
  docker exec "$DB" psql -U postgres -v ON_ERROR_STOP=1 -qAt -c \
    "select vault.create_secret('$MORT_PASSWORD_ATTESTATION_SECRET', 'mort_password_attestation_secret', 'replica test secret')" >>"$OUT/build.log"
  export PASSWORD_GUARD_PORT=55399 PASSWORD_GUARD_URL="http://127.0.0.1:55399/password-guard"
  if curl -s -o /dev/null "http://127.0.0.1:55399/"; then echo "port 55399 already in use (stale password-guard?)"; exit 1; fi
  deno run --no-config --node-modules-dir=none --allow-net --allow-env "$ROOT/scripts/qa/replica/password-guard-serve.ts" >"$OUT/password-guard.log" 2>&1 &
  GUARD_PID=$!
  for _ in $(seq 1 60); do grep -q "password-guard on" "$OUT/password-guard.log" && break; kill -0 "$GUARD_PID" 2>/dev/null || { cat "$OUT/password-guard.log"; exit 1; }; sleep 0.5; done
  RUN_PASSWORD=1
fi

cd "$ROOT"
export ACTORS_OUT="$OUT/actors.json" JOURNEY_RESULTS="$OUT/journeys.json" AUTHZ_RESULTS="$OUT/authz.json"
set +e
node scripts/qa/replica/journeys.mjs | tee "$OUT/journeys.log"; J=${PIPESTATUS[0]}
# The adversarial Storage/RPC suite requires identities emitted by the normal
# signup/onboarding journeys. If the journey aborts before writing that fixture,
# skip the dependent suite instead of producing a misleading ENOENT stack trace.
if [ ! -s "$ACTORS_OUT" ]; then
  echo "authz: SKIPPED because journeys did not produce actor fixtures (journey exit $J)"
  exit 1
fi
node scripts/qa/replica/authz.mjs | tee "$OUT/authz.log"; A=${PIPESTATUS[0]}
P=0
if [ "${RUN_PASSWORD:-0}" = "1" ]; then
  PASSWORD_RESULTS="$OUT/password.json" node scripts/qa/replica/password.mjs | tee "$OUT/password.log"; P=${PIPESTATUS[0]}
  docker logs supabase_auth_mort-production-replica 2>&1 | grep -o 'MORT_PASSWORD_ATTESTATION_[A-Z]*' | sort | uniq -c >"$OUT/auth-attestation-rejections.txt" || true
  echo "database rejections recorded by Auth:"; cat "$OUT/auth-attestation-rejections.txt"
fi
set -e
node -e '
const j=require(process.argv[1]), a=require(process.argv[2]);
const f=[...j,...a].filter(r=>!r.pass);
console.log(`journeys ${j.length-j.filter(r=>!r.pass).length}/${j.length}, authz ${a.length-a.filter(r=>!r.pass).length}/${a.length}`);
process.exit(f.length?1:0);' "$OUT/journeys.json" "$OUT/authz.json"
if [ "$J" != 0 ] || [ "$A" != 0 ] || [ "$P" != 0 ]; then
  exit 1
fi
if [ -f "$OUT/unresolved-production-migrations.txt" ] && grep -Eq '^[[:space:]]*[^#[:space:]]' "$OUT/unresolved-production-migrations.txt"; then
  echo "Replica functional tests passed on a partial replay, but acceptance is blocked by unresolved production migration sources."
  exit 1
fi
