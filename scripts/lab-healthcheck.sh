#!/usr/bin/env bash
# Quick morning health check for the homelab monitoring stack.
# Checks Docker containers, service HTTP health endpoints, Prometheus targets,
# active alerts, and basic host disk/RAM/load stats.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

# Defaults (can be overridden by .env or CLI flags)
BIND_ADDRESS="127.0.0.1"
PROMETHEUS_PORT="9090"
ALERTMANAGER_PORT="9093"
GRAFANA_PORT="3000"

if [[ -f "$ROOT_DIR/.env" ]]; then
  while IFS='=' read -r key val; do
    [[ -z "$key" || "$key" =~ ^[[:space:]]*# ]] && continue
    val="${val%$'\r'}"
    val="${val%\"}"
    val="${val#\"}"
    val="${val%\'}"
    val="${val#\'}"
    case "$key" in
      BIND_ADDRESS) BIND_ADDRESS="$val" ;;
      PROMETHEUS_PORT) PROMETHEUS_PORT="$val" ;;
      ALERTMANAGER_PORT) ALERTMANAGER_PORT="$val" ;;
      GRAFANA_PORT) GRAFANA_PORT="$val" ;;
    esac
  done < "$ROOT_DIR/.env"
fi

# 0.0.0.0 means listening on all interfaces, so probe loopback locally
PROBE_HOST="$BIND_ADDRESS"
if [[ "$PROBE_HOST" == "0.0.0.0" || -z "$PROBE_HOST" ]]; then
  PROBE_HOST="127.0.0.1"
fi

PROM_URL="http://${PROBE_HOST}:${PROMETHEUS_PORT}"
AM_URL="http://${PROBE_HOST}:${ALERTMANAGER_PORT}"
GRAFANA_URL="http://${PROBE_HOST}:${GRAFANA_PORT}"

usage() {
  cat <<EOF
Usage: $(basename "$0") [OPTIONS]

Run a quick health check across the homelab monitoring containers and host.

Options:
  --prom-url URL       Prometheus base URL (default: $PROM_URL)
  --am-url URL         Alertmanager base URL (default: $AM_URL)
  --grafana-url URL    Grafana base URL (default: $GRAFANA_URL)
  -h, --help           Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --prom-url)
      PROM_URL="$2"
      shift 2
      ;;
    --am-url)
      AM_URL="$2"
      shift 2
      ;;
    --grafana-url)
      GRAFANA_URL="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

FAILURES=0
WARNINGS=0

pass() { printf "  [PASS] %s\n" "$1"; }
warn() { printf "  [WARN] %s\n" "$1"; WARNINGS=$((WARNINGS + 1)); }
fail() { printf "  [FAIL] %s\n" "$1"; FAILURES=$((FAILURES + 1)); }

echo "=== Homelab Monitoring Health Check ($(date '+%Y-%m-%d %H:%M:%S %Z')) ==="
echo

# 1. Container status
echo "1) Docker Containers"
EXPECTED_CONTAINERS=(
  "homelab-prometheus"
  "homelab-alertmanager"
  "homelab-node-exporter"
  "homelab-cadvisor"
  "homelab-blackbox-exporter"
  "homelab-grafana"
)

if ! command -v docker >/dev/null 2>&1; then
  fail "docker CLI not found in PATH"
elif ! docker info >/dev/null 2>&1; then
  fail "Docker daemon is not running or current user lacks permission"
else
  for cname in "${EXPECTED_CONTAINERS[@]}"; do
    state="$(docker inspect --format '{{.State.Status}}' "$cname" 2>/dev/null || echo "missing")"
    health="$(docker inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "$cname" 2>/dev/null || echo "missing")"
    if [[ "$state" != "running" ]]; then
      fail "$cname is $state"
    elif [[ "$health" == "unhealthy" ]]; then
      fail "$cname is running but unhealthy"
    elif [[ "$health" == "starting" ]]; then
      warn "$cname is still starting up"
    else
      if [[ "$health" != "none" ]]; then
        pass "$cname ($state, health: $health)"
      else
        pass "$cname ($state)"
      fi
    fi
  done
fi
echo

# 2. HTTP endpoint checks
echo "2) Service HTTP Endpoints"
check_http() {
  local name="$1"
  local url="$2"
  if curl -fsS --max-time 5 "$url" >/dev/null 2>&1; then
    pass "$name reachable ($url)"
  else
    fail "$name did not respond cleanly ($url)"
  fi
}

if ! command -v curl >/dev/null 2>&1; then
  fail "curl not found in PATH"
else
  check_http "Prometheus"   "${PROM_URL}/-/healthy"
  check_http "Alertmanager" "${AM_URL}/-/healthy"
  check_http "Grafana"      "${GRAFANA_URL}/api/health"
fi
echo

# 3. Prometheus targets & active alerts
echo "3) Prometheus Targets & Firing Alerts"
if command -v curl >/dev/null 2>&1 && command -v python3 >/dev/null 2>&1; then
  targets_json="$(curl -fsS --max-time 5 "${PROM_URL}/api/v1/targets" 2>/dev/null || true)"
  if [[ -z "$targets_json" ]]; then
    fail "Could not query Prometheus /api/v1/targets"
  else
    target_report="$(python3 - "$targets_json" <<'PY'
import json, sys
data = json.loads(sys.argv[1])
active = data.get("data", {}).get("activeTargets", [])
down = [
    f"{t.get('labels', {}).get('job', '?')}:{t.get('labels', {}).get('instance', '?')} ({t.get('lastError', 'no error')})"
    for t in active if t.get("health") != "up"
]
print(f"TOTAL={len(active)}")
for d in down:
    print(f"DOWN={d}")
PY
)"
    total_targets="$(echo "$target_report" | awk -F= '/^TOTAL=/{print $2}')"
    down_lines="$(echo "$target_report" | grep '^DOWN=' || true)"
    if [[ -z "$down_lines" ]]; then
      pass "All ${total_targets:-0} active Prometheus targets are UP"
    else
      while IFS= read -r line; do
        fail "Target down -> ${line#DOWN=}"
      done <<< "$down_lines"
    fi
  fi

  alerts_json="$(curl -fsS --max-time 5 "${PROM_URL}/api/v1/alerts" 2>/dev/null || true)"
  if [[ -z "$alerts_json" ]]; then
    warn "Could not query Prometheus /api/v1/alerts"
  else
    firing_lines="$(python3 - "$alerts_json" <<'PY'
import json, sys
data = json.loads(sys.argv[1])
alerts = data.get("data", {}).get("alerts", [])
for a in alerts:
    if a.get("state") == "firing":
        labels = a.get("labels", {})
        print(f"[{labels.get('severity', '?')}] {labels.get('alertname', '?')} ({labels.get('instance', 'n/a')})")
PY
)"
    if [[ -z "$firing_lines" ]]; then
      pass "Zero firing alerts"
    else
      while IFS= read -r line; do
        warn "Firing alert: $line"
      done <<< "$firing_lines"
    fi
  fi
else
  warn "Skipping Prometheus API checks (requires curl and python3)"
fi
echo

# 4. Host quick snapshot
echo "4) Host Snapshot"
root_pct="$(df -P / | awk 'NR==2 {gsub(/%/, "", $5); print $5}')"
root_avail="$(df -hP / | awk 'NR==2 {print $4}')"
if [[ -n "$root_pct" ]]; then
  if (( root_pct >= 90 )); then
    fail "Root filesystem at ${root_pct}% used (${root_avail} free)"
  elif (( root_pct >= 80 )); then
    warn "Root filesystem at ${root_pct}% used (${root_avail} free)"
  else
    pass "Root filesystem at ${root_pct}% used (${root_avail} free)"
  fi
fi

if command -v free >/dev/null 2>&1; then
  mem_line="$(free -h | awk '/^Mem:/ {printf "%s used / %s total (avail: %s)", $3, $2, $7}')"
  pass "Memory: $mem_line"
fi

if [[ -r /proc/loadavg ]]; then
  read -r l1 l5 l15 _ < /proc/loadavg
  pass "Load average: $l1 $l5 $l15"
fi

echo
echo "=== Summary: $FAILURES failure(s), $WARNINGS warning(s) ==="
if (( FAILURES > 0 )); then
  exit 1
fi
exit 0
