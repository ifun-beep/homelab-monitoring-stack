#!/usr/bin/env bash
# Validates Prometheus rules + Alertmanager config, and can fire a harmless
# synthetic test alert into Alertmanager to verify routing/notifications.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

PROM_IMAGE="prom/prometheus:v2.55.1"
AM_IMAGE="prom/alertmanager:v0.27.0"
BIND_ADDRESS="127.0.0.1"
ALERTMANAGER_PORT="9093"

if [[ -f "$ROOT_DIR/.env" ]]; then
  while IFS='=' read -r key val; do
    [[ -z "$key" || "$key" =~ ^[[:space:]]*# ]] && continue
    val="${val%\"}"
    val="${val#\"}"
    val="${val%\'}"
    val="${val#\'}"
    case "$key" in
      BIND_ADDRESS) BIND_ADDRESS="$val" ;;
      ALERTMANAGER_PORT) ALERTMANAGER_PORT="$val" ;;
    esac
  done < "$ROOT_DIR/.env"
fi

PROBE_HOST="$BIND_ADDRESS"
if [[ "$PROBE_HOST" == "0.0.0.0" || -z "$PROBE_HOST" ]]; then
  PROBE_HOST="127.0.0.1"
fi
AM_URL="http://${PROBE_HOST}:${ALERTMANAGER_PORT}"

RUN_RULES=false
FIRE_TEST_ALERT=false
DRY_RUN=false

usage() {
  cat <<EOF
Usage: $(basename "$0") [OPTIONS]

Validate Prometheus & Alertmanager configs and optionally send a synthetic test alert.

Options:
  --rules        Run promtool config check, alert unit tests, and amtool check-config (default)
  --fire         Send a harmless synthetic test alert (auto-expires in 5m) to Alertmanager
  --am-url URL   Alertmanager base URL (default: $AM_URL)
  --dry-run      Print the synthetic alert payload without sending it
  -h, --help     Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --rules)
      RUN_RULES=true
      shift
      ;;
    --fire)
      FIRE_TEST_ALERT=true
      shift
      ;;
    --am-url)
      AM_URL="$2"
      shift 2
      ;;
    --dry-run)
      DRY_RUN=true
      shift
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

run_promtool() {
  if command -v promtool >/dev/null 2>&1; then
    (cd "$ROOT_DIR" && promtool "$@")
  else
    # Rewrite local prometheus/ paths to /etc/prometheus/ when running in container
    local mapped=()
    for arg in "$@"; do
      if [[ "$arg" == prometheus/* ]]; then
        mapped+=("/etc/prometheus/${arg#prometheus/}")
      else
        mapped+=("$arg")
      fi
    done
    docker run --rm --entrypoint promtool \
      -v "$ROOT_DIR/prometheus:/etc/prometheus:ro" \
      "$PROM_IMAGE" "${mapped[@]}"
  fi
}

run_amtool() {
  if command -v amtool >/dev/null 2>&1; then
    (cd "$ROOT_DIR" && amtool "$@")
  else
    local mapped=()
    for arg in "$@"; do
      if [[ "$arg" == alertmanager/* ]]; then
        mapped+=("/etc/alertmanager/${arg#alertmanager/}")
      else
        mapped+=("$arg")
      fi
    done
    docker run --rm --entrypoint amtool \
      -v "$ROOT_DIR/alertmanager:/etc/alertmanager:ro" \
      "$AM_IMAGE" "${mapped[@]}"
  fi
}

if [[ "$RUN_RULES" == false && "$FIRE_TEST_ALERT" == false ]]; then
  RUN_RULES=true
fi

if [[ "$RUN_RULES" == true ]]; then
  echo "1) Checking prometheus.yml + alert rule syntax..."
  run_promtool check config prometheus/prometheus.yml

  echo "2) Running Prometheus alert unit tests..."
  run_promtool test rules prometheus/tests/alerts_test.yml

  echo "3) Checking alertmanager.yml..."
  run_amtool check-config alertmanager/alertmanager.yml
  echo "All config and rule checks passed."
fi

if [[ "$FIRE_TEST_ALERT" == true ]]; then
  starts_at="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  # Auto-resolve after 5 minutes so a test alert never lingers forever
  ends_at="$(python3 -c 'import datetime as dt; print((dt.datetime.now(dt.timezone.utc) + dt.timedelta(minutes=5)).strftime("%Y-%m-%dT%H:%M:%SZ"))')"

  payload="$(cat <<EOF
[
  {
    "labels": {
      "alertname": "HomelabTestAlert",
      "severity": "warning",
      "category": "test",
      "resource": "smoke-test",
      "instance": "homelab-host"
    },
    "annotations": {
      "summary": "Synthetic test alert from scripts/test-alerts.sh",
      "description": "Triggered manually to verify Alertmanager routing and receivers. Auto-resolves in 5 minutes."
    },
    "startsAt": "${starts_at}",
    "endsAt": "${ends_at}"
  }
]
EOF
)"

  echo
  echo "Sending synthetic HomelabTestAlert to ${AM_URL}/api/v2/alerts..."
  if [[ "$DRY_RUN" == true ]]; then
    echo "[dry-run] Payload:"
    echo "$payload"
    exit 0
  fi

  curl -fsS -X POST "${AM_URL}/api/v2/alerts" \
    -H "Content-Type: application/json" \
    -d "$payload"
  echo "Test alert accepted. Check ${AM_URL} (or your configured webhook) to confirm delivery."
fi
