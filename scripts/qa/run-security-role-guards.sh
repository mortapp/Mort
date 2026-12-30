#!/usr/bin/env bash
# Run defensive security role guards against an isolated local database.
# Never point this script at a hosted or production project.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SQL="$ROOT/scripts/qa/security-role-guards.sql"

if [[ -n "${MORT_SECURITY_DB_URL:-}" ]]; then
  case "$MORT_SECURITY_DB_URL" in
    *jxbnrkasktbhtiujkhay*|*supabase.co*)
      echo "Refusing to run security guards against a hosted project." >&2
      exit 2
      ;;
  esac
  psql "$MORT_SECURITY_DB_URL" -v ON_ERROR_STOP=1 -f "$SQL"
  exit 0
fi

if [[ -n "${PGHOST:-}" || -n "${PGDATABASE:-}" ]]; then
  psql -v ON_ERROR_STOP=1 -f "$SQL"
  exit 0
fi

echo "Set MORT_SECURITY_DB_URL to a local database URL, or set PGHOST/PGDATABASE." >&2
exit 2
