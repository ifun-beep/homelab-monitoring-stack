#!/usr/bin/env bash
# Automated backup for Grafana and Alertmanager Docker volumes with retention pruning.
# Briefly stops each container while archiving so SQLite / boltdb files aren't copied mid-write,
# and guarantees stopped containers are started back up via an EXIT trap.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

BACKUP_DIR="$ROOT_DIR/backups"
KEEP_DAYS=7
INCLUDE_PROMETHEUS=false
DRY_RUN=false
ALPINE_IMAGE="alpine:3.20"

usage() {
  cat <<EOF
Usage: $(basename "$0") [OPTIONS]

Back up homelab monitoring Docker volumes to compressed tarballs with SHA-256 checksums.

Options:
  --backup-dir DIR       Destination directory (default: $BACKUP_DIR)
  --keep-days N          Delete backups older than N days (default: $KEEP_DAYS)
  --include-prometheus   Also back up homelab-prometheus-data (skipped by default)
  --dry-run              Print what would run without stopping containers or writing files
  -h, --help             Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --backup-dir)
      BACKUP_DIR="$2"
      shift 2
      ;;
    --keep-days)
      KEEP_DAYS="$2"
      shift 2
      ;;
    --include-prometheus)
      INCLUDE_PROMETHEUS=true
      shift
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

STOPPED_SERVICES=()

restart_stopped_services() {
  if [[ "$DRY_RUN" == true || ${#STOPPED_SERVICES[@]} -eq 0 ]]; then
    return
  fi
  echo "Starting stopped services back up: ${STOPPED_SERVICES[*]}"
  (cd "$ROOT_DIR" && docker compose start "${STOPPED_SERVICES[@]}") || true
}
trap restart_stopped_services EXIT

backup_volume() {
  local service="$1"
  local volume="$2"
  local stamp="$3"
  local archive_name="${service}-${stamp}.tar.gz"
  local archive_path="${BACKUP_DIR}/${archive_name}"

  echo "-> Backing up volume '$volume' (service: $service) -> $archive_path"
  if [[ "$DRY_RUN" == true ]]; then
    echo "   [dry-run] would stop $service, archive $volume via $ALPINE_IMAGE, write .sha256, and start $service"
    return
  fi

  if ! docker volume inspect "$volume" >/dev/null 2>&1; then
    echo "   [skip] Volume '$volume' does not exist yet."
    return
  fi

  local was_running
  was_running="$(docker inspect --format '{{.State.Running}}' "homelab-${service}" 2>/dev/null || echo "false")"

  if [[ "$was_running" == "true" ]]; then
    (cd "$ROOT_DIR" && docker compose stop "$service")
    STOPPED_SERVICES+=("$service")
  fi

  docker run --rm \
    -v "${volume}:/data:ro" \
    -v "${BACKUP_DIR}:/backup" \
    "$ALPINE_IMAGE" \
    tar czf "/backup/${archive_name}" -C /data .

  if command -v sha256sum >/dev/null 2>&1; then
    (cd "$BACKUP_DIR" && sha256sum "$archive_name" > "${archive_name}.sha256")
  fi

  if [[ "$was_running" == "true" ]]; then
    (cd "$ROOT_DIR" && docker compose start "$service")
    # Remove service from the EXIT trap list once restarted cleanly
    local remaining=()
    for s in ${STOPPED_SERVICES[@]+"${STOPPED_SERVICES[@]}"}; do
      if [[ "$s" != "$service" ]]; then
        remaining+=("$s")
      fi
    done
    STOPPED_SERVICES=(${remaining[@]+"${remaining[@]}"})
  fi
}

if [[ "$DRY_RUN" == false ]]; then
  if ! command -v docker >/dev/null 2>&1; then
    echo "Error: docker CLI not found." >&2
    exit 1
  fi
  mkdir -p "$BACKUP_DIR"
  BACKUP_DIR="$(cd "$BACKUP_DIR" && pwd)"
fi

STAMP="$(date +%Y-%m-%d_%H%M%S)"
echo "=== Homelab Monitoring Backup ($STAMP) ==="

backup_volume "grafana" "homelab-grafana-data" "$STAMP"
backup_volume "alertmanager" "homelab-alertmanager-data" "$STAMP"

if [[ "$INCLUDE_PROMETHEUS" == true ]]; then
  backup_volume "prometheus" "homelab-prometheus-data" "$STAMP"
fi

echo "-> Pruning backups older than ${KEEP_DAYS} day(s) in $BACKUP_DIR"
if [[ "$DRY_RUN" == true ]]; then
  echo "   [dry-run] would remove *.tar.gz and *.sha256 older than +${KEEP_DAYS} days"
elif [[ -d "$BACKUP_DIR" ]]; then
  find "$BACKUP_DIR" -maxdepth 1 -type f \( -name '*.tar.gz' -o -name '*.tar.gz.sha256' \) -mtime +"$KEEP_DAYS" -print -delete
fi

echo "=== Backup complete ==="
