$ErrorActionPreference = 'Stop'
$dir = Split-Path -Parent $MyInvocation.MyCommand.Path
$authFile = Join-Path $dir '.auth_b64'
if (-not (Test-Path $authFile)) {
    throw "Missing OpenObserve auth file: $authFile"
}
$env:OPENOBSERVE_AUTH_B64 = (Get-Content -Raw -Path $authFile).Trim()
$bin = Join-Path (Split-Path -Parent (Split-Path -Parent $dir)) '.local\bin\otelcol-host.exe'
& $bin "--config=$(Join-Path $dir 'otelcol.yaml')"
exit $LASTEXITCODE
