#!/usr/bin/env bash
# ==============================================================================
# probe.sh - Collect live facts about the Ryzen machine.
#
# Writes docs/device-info.md (IP, SSH banner, open ports, process-compose).
# Reads connection values from device.local.txt (see device.local.example.txt).
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
LOCAL_ENV="$ROOT_DIR/device.local.txt"
OUT="$ROOT_DIR/docs/device-info.md"

IP="192.168.15.18"
HOST="ryzen.home.arpa"
PC_PORT=9001
# shellcheck disable=SC1090
[[ -f "$LOCAL_ENV" ]] && source "$LOCAL_ENV"
IP="${RYZEN_IP:-$IP}"
HOST="${RYZEN_HOST:-$HOST}"
PC_PORT="${PROCESS_COMPOSE_PORT:-$PC_PORT}"

port_open() {
    timeout 1 bash -c "exec 3<>/dev/tcp/$IP/$1" 2>/dev/null
}

ssh_banner() {
    timeout 3 bash -c "exec 3<>/dev/tcp/$IP/22; dd bs=1 count=60 <&3 2>/dev/null" | tr -d '\0' | head -n 1
}

{
    echo "# Ryzen - device info"
    echo
    echo "Generated: $(date '+%Y-%m-%d %H:%M:%S %z') by \`scripts/probe.sh\`."
    echo
    echo "| | |"
    echo "| --- | --- |"
    echo "| Address | \`$IP\` (\`$HOST\`) |"
    if ping -c1 -W1 "$IP" >/dev/null 2>&1; then
        echo "| Reachable | yes (ICMP) |"
    else
        echo "| Reachable | no ICMP reply |"
    fi
    echo "| SSH banner | \`$(ssh_banner)\` |"
    echo
    echo "## Open ports"
    echo
    echo "| Port | State |"
    echo "| --- | --- |"
    for p in 22 139 445 3389 5985 "$PC_PORT"; do
        if port_open "$p"; then
            echo "| $p | open |"
        else
            echo "| $p | closed |"
        fi
    done
    echo
    echo "## process-compose"
    echo
    if port_open "$PC_PORT"; then
        echo '```json'
        curl -sm 2 "http://$IP:$PC_PORT/processes" 2>/dev/null | python3 -m json.tool 2>/dev/null || echo "(unavailable)"
        echo '```'
    else
        echo "Port $PC_PORT closed - process-compose not reachable."
    fi
} > "$OUT"

echo "Wrote $OUT"
