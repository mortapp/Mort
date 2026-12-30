$ErrorActionPreference = "Stop"

Set-Location -LiteralPath (Resolve-Path "$PSScriptRoot\..")
. "$PSScriptRoot\resolve-supabase-cli.ps1"

if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
  throw "Docker is not installed or not on PATH. Supabase local development requires Docker."
}

try {
  docker info | Out-Null
} catch {
  throw "Docker is installed but the daemon is not running. Start Docker Desktop, then rerun this script."
}

# Local Edge Functions read secrets from supabase/functions/.env.
# The generic chain already contains the support schema, so local QA must
# enable the runtime. This file is gitignored and does not change hosted
# production, which stays fail-closed until SUPPORT_SCHEMA_READY is set there.
$functionsEnv = Join-Path (Get-Location) "supabase\functions\.env"
$existing = ""
if (Test-Path -LiteralPath $functionsEnv) {
  $existing = Get-Content -LiteralPath $functionsEnv -Raw
}
if ($existing -notmatch '(?m)^SUPPORT_SCHEMA_READY=') {
  Add-Content -LiteralPath $functionsEnv -Value "SUPPORT_SCHEMA_READY=true"
}

Write-Host "Starting local Supabase only. This does not touch the linked remote project." -ForegroundColor Cyan
$result = Invoke-SupabaseCli -Arguments @("start")
$result.Output
if ($result.ExitCode -ne 0 -or ($result.Output -join "`n") -match "failed to connect|docker API|error during connect") {
  throw "supabase start failed. Start Docker Desktop, then rerun this script."
}
Write-Host "Copy the local API URL and anon key from the output into .env.local for local QA."
