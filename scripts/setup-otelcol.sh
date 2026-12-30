#!/usr/bin/env bash
# ==============================================================================
# setup-otelcol.sh - Install minimal OpenTelemetry hostmetrics collector
# (otelcol-host.exe) on Windows Ryzen under process-compose so it appears in
# OpenObserve -> Infrastructure -> Hosts as "ryzen".
#
# Runs on Asus and deploys over SSH/SCP using ~/.credentials (NAS_HOST,
# NAS_USER, NAS_PASSWORD, OPENOBSERVE_USER, OPENOBSERVE_PASSWORD).
#
# Usage: ./scripts/setup-otelcol.sh [--update]
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
CONFIG_DIR="$ROOT_DIR/config"

UPDATE_BIN=0
for arg in "$@"; do
    case "$arg" in
        --update) UPDATE_BIN=1 ;;
        -h|--help)
            sed -n '2,12p' "$0"
            exit 0
            ;;
        *) echo "ERROR: unknown option: $arg" >&2; exit 2 ;;
    esac
done

if [[ -f "$HOME/.credentials" ]]; then
    set -a
    # shellcheck source=/dev/null
    . "$HOME/.credentials"
    set +a
fi

HOST="${RYZEN_IP:-${NAS_HOST:?NAS_HOST not set in ~/.credentials}}"
USER_NAME="${RYZEN_USER:-${NAS_USER:?NAS_USER not set in ~/.credentials}}"
PASS="${NAS_PASSWORD:?NAS_PASSWORD not set in ~/.credentials}"
OO_USER="${OPENOBSERVE_USER:-admin@local.arpa}"
OO_PASS="${OPENOBSERVE_PASSWORD:?OPENOBSERVE_PASSWORD not set in ~/.credentials}"

OTEL_REPO="${OTELCOL_SOURCE_REPO:-$HOME/dev/setup-motog8power}"
OTEL_BIN_LOCAL="${OTELCOL_WIN_BIN:-$OTEL_REPO/.build/openobserve/otelcol-host.exe}"

log() { printf '==> %s\n' "$*"; }

for dep in sshpass ssh scp base64; do
    command -v "$dep" >/dev/null 2>&1 || { echo "ERROR: missing $dep" >&2; exit 1; }
done

if [[ ! -f "$OTEL_BIN_LOCAL" || "$UPDATE_BIN" -eq 1 ]]; then
    log "cross-building Windows amd64 otelcol-host.exe"
    [[ -x "$OTEL_REPO/.build/openobserve/ocb" ]] || "$OTEL_REPO/scripts/build/build-otelcol.sh"
    (cd "$OTEL_REPO" && CGO_ENABLED=0 GOOS=windows GOARCH=amd64 .build/openobserve/ocb --config=openobserve/otelcol-manifest.yaml --ldflags="-s -w")
    cp "$OTEL_REPO/.build/openobserve/otelcol-src/otelcol-host.exe" "$OTEL_BIN_LOCAL"
fi

export SSHPASS="$PASS"
SSH_OPTS=(-o ConnectTimeout=10 -o StrictHostKeyChecking=accept-new -o LogLevel=ERROR)
rssh() { sshpass -e ssh "${SSH_OPTS[@]}" "$USER_NAME@$HOST" "$@"; }
rscp() { sshpass -e scp "${SSH_OPTS[@]}" "$@"; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
(umask 077 && printf '%s:%s' "$OO_USER" "$OO_PASS" | base64 -w0 > "$TMP/.auth_b64")

log "preparing directories on $USER_NAME@$HOST"
rssh 'powershell -NoProfile -Command "New-Item -ItemType Directory -Force -Path C:\Users\rvsil\.local\bin, C:\Users\rvsil\.config\otelcol | Out-Null"'

has_bin="$(rssh 'powershell -NoProfile -Command "if (Test-Path C:\Users\rvsil\.local\bin\otelcol-host.exe) { Write-Output yes }"' | tr -d '\r\n')"
if [[ "$has_bin" != "yes" || "$UPDATE_BIN" -eq 1 ]]; then
    log "stopping otelcol-host before binary upload"
    rssh 'powershell -NoProfile -Command "try { Invoke-RestMethod -Method Post http://127.0.0.1:9001/process/stop/otelcol-host | Out-Null } catch {}; Stop-Process -Name otelcol-host -Force -ErrorAction SilentlyContinue; Start-Sleep -Seconds 2"'
    log "uploading otelcol-host.exe"
    rscp "$OTEL_BIN_LOCAL" "$USER_NAME@$HOST:C:/Users/rvsil/.local/bin/otelcol-host.exe"
else
    log "otelcol-host.exe already present on Ryzen (pass --update to replace)"
fi

log "uploading otelcol.yaml, run-otelcol.ps1 and .auth_b64"
rscp "$CONFIG_DIR/otelcol.yaml" "$USER_NAME@$HOST:C:/Users/rvsil/.config/otelcol/otelcol.yaml"
rscp "$CONFIG_DIR/run-otelcol.ps1" "$USER_NAME@$HOST:C:/Users/rvsil/.config/otelcol/run-otelcol.ps1"
rscp "$TMP/.auth_b64" "$USER_NAME@$HOST:C:/Users/rvsil/.config/otelcol/.auth_b64"

log "locking down .auth_b64 ACLs and validating otelcol.yaml"
rssh 'powershell -NoProfile -Command -' <<'PS'
$ErrorActionPreference = 'Stop'
$auth = 'C:\Users\rvsil\.config\otelcol\.auth_b64'
icacls $auth /inheritance:r /grant:r "SYSTEM:(R)" "Administrators:(F)" "rvsil:(F)" | Out-Null
$env:OPENOBSERVE_AUTH_B64 = (Get-Content -Raw $auth).Trim()
& 'C:\Users\rvsil\.local\bin\otelcol-host.exe' validate --config='C:\Users\rvsil\.config\otelcol\otelcol.yaml'
Write-Host 'RYZEN CONFIG VALID'
PS

log "ensuring otelcol-host is registered in Ryzen process-compose.yaml and running"
cat >"$TMP/register-otelcol.ps1" <<'PS'
$ErrorActionPreference = 'Stop'
$pcFile = 'C:\Users\rvsil\.config\process-compose\process-compose.yaml'
$content = Get-Content -Raw $pcFile
if ($content -notmatch '(?m)^\s*otelcol-host:') {
    $block = @(
        ''
        '  otelcol-host:'
        '    command: powershell -NoProfile -ExecutionPolicy Bypass -File C:\Users\rvsil\.config\otelcol\run-otelcol.ps1'
        '    working_dir: C:\Users\rvsil\.config\otelcol'
        '    readiness_probe:'
        '      http_get:'
        '        host: 127.0.0.1'
        '        port: 13133'
        '        path: /'
        '      initial_delay_seconds: 5'
        '      period_seconds: 10'
        '      timeout_seconds: 3'
        '      failure_threshold: 15'
        '    availability:'
        '      restart: always'
        '      backoff_seconds: 5'
    ) -join "`r`n"
    [System.IO.File]::WriteAllText($pcFile, ($content.TrimEnd() + "`r`n" + $block + "`r`n"), (New-Object System.Text.UTF8Encoding($false)))
    Write-Host 'Added otelcol-host to process-compose.yaml'
} else {
    Write-Host 'otelcol-host already present in process-compose.yaml'
}
& 'C:\Users\rvsil\.local\bin\process-compose.exe' project update -f $pcFile -p 9001
$procs = (Invoke-RestMethod http://127.0.0.1:9001/processes).data
$otel = $procs | Where-Object { $_.name -eq 'otelcol-host' }
if ($otel -and $otel.is_running) {
    Invoke-RestMethod -Method Post http://127.0.0.1:9001/process/restart/otelcol-host | Out-Null
} else {
    Invoke-RestMethod -Method Post http://127.0.0.1:9001/process/start/otelcol-host | Out-Null
}
Start-Sleep -Seconds 5
(Invoke-RestMethod http://127.0.0.1:9001/processes).data | Select-Object name, status, is_ready, pid | Format-Table -AutoSize
Write-Host ("otelcol-host health: " + (Invoke-RestMethod http://127.0.0.1:13133/ | ConvertTo-Json -Compress))
PS
rscp "$TMP/register-otelcol.ps1" "$USER_NAME@$HOST:C:/Users/rvsil/.config/otelcol/register-otelcol.ps1"
rssh 'powershell -NoProfile -ExecutionPolicy Bypass -File C:\Users\rvsil\.config\otelcol\register-otelcol.ps1'
rssh 'powershell -NoProfile -Command "Remove-Item -Force -ErrorAction SilentlyContinue C:\Users\rvsil\.config\otelcol\register-otelcol.ps1"'
