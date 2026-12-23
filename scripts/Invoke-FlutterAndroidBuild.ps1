function Invoke-FlutterAndroidBuild {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $true)]
    [string[]]$Arguments,
    [Parameter(Mandatory = $true)]
    [string]$Label,
    [ValidateRange(1, 6)]
    [int]$MaxAttempts = 4
  )

  $safeLabel = $Label -replace '[^A-Za-z0-9_-]', '-'
  for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {
    $logPath = Join-Path ([System.IO.Path]::GetTempPath()) "mort-$safeLabel-gradle-attempt-$attempt.log"
    & flutter @Arguments 2>&1 | Tee-Object -FilePath $logPath
    $buildExitCode = $LASTEXITCODE
    if ($buildExitCode -eq 0) {
      return
    }

    $logText = Get-Content -LiteralPath $logPath -Raw -ErrorAction SilentlyContinue
    $transientRepositoryFailure = $logText -match '(?i)(HTTP\s*(429|502|503|504)|status code (429|502|503|504)|too many requests|connection reset|read timed out|temporary failure in name resolution)'
    if (-not $transientRepositoryFailure) {
      throw "$Label failed with exit code $buildExitCode. Gradle log: $logPath"
    }
    if ($attempt -ge $MaxAttempts) {
      throw "$Label remained blocked by transient repository errors after $MaxAttempts attempts. Gradle log: $logPath"
    }

    $waitSeconds = [int][Math]::Min(60, 15 * [Math]::Pow(2, $attempt - 1))
    Write-Warning "$Label hit a transient Maven/Gradle repository error. Retrying attempt $($attempt + 1)/$MaxAttempts in $waitSeconds seconds."
    Start-Sleep -Seconds $waitSeconds
  }
}
