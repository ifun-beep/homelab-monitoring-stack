# Homelab Monitoring Stack

A practical, self-hosted monitoring and alerting stack built with Docker Compose, Prometheus, and Grafana, along with custom health-check scripts and incident runbooks.

## Why I Built This

When you run a few self-hosted services at home (or manage a handful of Linux VMs at work), you usually only find out something broke when a service stops responding or a disk fills up and crashes Docker.

I wanted to stop guessing and build a real, reproducible monitoring setup from scratch — the same kind of tooling I see used in production IT and junior sysadmin/NOC environments, just scaled down for a single Linux host and a small home network. Instead of clicking around in UIs and forgetting how everything was configured two months later, I'm keeping the entire stack, dashboards, alert rules, and troubleshooting docs in Git.

## Current Status (7-Day Build)

I'm building and documenting this stack incrementally over 7 days so each layer is tested before moving on:

- [x] **Day 1:** Core stack (`docker-compose.yml`), Prometheus, Node Exporter, cAdvisor, network layout, and initial docs
- [x] **Day 2:** Grafana with provisioned datasources & host overview dashboard-as-code
- [x] **Day 3:** Network & endpoint probing with Blackbox Exporter (HTTP, TCP, ICMP, SSL expiry) + Network & Endpoints dashboard
- [x] **Day 4:** Alertmanager + practical alert rules (disk space, host down, container restarts, expiring certs) + `promtool` unit tests
- [x] **Day 5:** Bash & Python diagnostic scripts (morning health check, SSL checker, automated backups)
- [ ] **Day 6:** Incident response runbooks, simulated postmortem, and GitHub Actions config validation
- [ ] **Day 7:** Security hardening checklist, troubleshooting FAQ, and `v1.0.0` release

## What's Running Today (Day 5)

| Service | Image | Purpose | Exposed on Host? |
| :--- | :--- | :--- | :--- |
| **Prometheus** | `prom/prometheus:v2.55.1` | Scrapes metrics, evaluates alert rules (15d retention) | `127.0.0.1:9090` |
| **Alertmanager** | `prom/alertmanager:v0.27.0` | Groups, inhibits, and routes firing alerts | `127.0.0.1:9093` |
| **Grafana** | `grafana/grafana:11.4.0` | Dashboards & visualization (auto-provisioned from Git) | `127.0.0.1:3000` |
| **Node Exporter** | `prom/node-exporter:v1.8.2` | Collects Linux host CPU, RAM, disk, and NIC stats | Internal only (`monitoring-net`) |
| **cAdvisor** | `gcr.io/cadvisor/cadvisor:v0.49.1` | Tracks per-container CPU, memory, and disk I/O | Internal only (`monitoring-net`) |
| **Blackbox Exporter** | `prom/blackbox-exporter:v0.25.0` | Probes HTTP(S), TCP, ICMP, and SSL cert expiry | Internal only (`monitoring-net`) |

Keeping exporters on an internal Docker bridge network instead of publishing every port to `0.0.0.0` was intentional — only Prometheus needs to reach them, and binding Prometheus, Alertmanager, and Grafana to `127.0.0.1` by default avoids accidentally exposing UIs on the LAN before firewall rules or a reverse proxy are in place.

## Quick Start

### Prerequisites
- Linux host (tested on Ubuntu 24.04 LTS)
- Docker Engine & Docker Compose plugin (`docker compose version`)

### Setup

```bash
git clone https://github.com/ifun-beep/homelab-monitoring-stack.git
cd homelab-monitoring-stack

# Copy the sample environment file and set your Grafana admin password
cp .env.example .env

# Validate the compose file before starting
docker compose config --quiet

# Start the stack in the background
docker compose up -d
```

### Verify Services & Dashboards

Check that all containers are up and healthy:

```bash
docker compose ps
```

If you're running this on a headless lab server, forward ports `9090`, `9093`, and `3000` over SSH to check Prometheus, Alertmanager, and Grafana safely from your workstation:

```bash
ssh -L 9090:127.0.0.1:9090 -L 9093:127.0.0.1:9093 -L 3000:127.0.0.1:3000 user@your-lab-server
```

- **Prometheus:** `http://localhost:9090/targets` — `prometheus`, `alertmanager`, `node-exporter`, `cadvisor`, `blackbox-exporter`, and the `blackbox-*` probe jobs should all report `UP`. Check `http://localhost:9090/alerts` to see loaded host, container, and network rules.
- **Alertmanager:** `http://localhost:9093` — defaults to a `homelab-default` receiver so it runs cleanly out of the box with zero fake webhook URLs. Uncomment the examples in `alertmanager/alertmanager.yml` when you're ready to wire up Discord, Slack, ntfy, or email.
- **Grafana:** `http://localhost:3000` — log in with the credentials from `.env`, then open **Dashboards → Homelab → Homelab Host & Container Overview** or **Homelab Network & Endpoints**.

### Run Alert Rule Unit Tests

If you have `promtool` installed locally:

```bash
promtool test rules prometheus/tests/alerts_test.yml
```

Or run it using the same Prometheus container image (mount `prometheus/` read-only):

```bash
docker run --rm --entrypoint promtool -v "$PWD/prometheus:/etc/prometheus:ro" \
  prom/prometheus:v2.55.1 test rules /etc/prometheus/tests/alerts_test.yml
```

## Day-to-Day Scripts & Makefile

Instead of memorizing long Docker and `curl` one-liners, the repo includes a `Makefile` and four small scripts under `scripts/`:

| Command / Script | What it does |
| :--- | :--- |
| `make health` (`scripts/lab-healthcheck.sh`) | Checks container health, HTTP endpoints, Prometheus targets, firing alerts, and host disk/RAM/load |
| `make ssl-check` (`scripts/check-ssl-certs.py`) | Checks TLS cert expiry directly from Python (reads `blackbox-ssl` targets in `prometheus/prometheus.yml` by default) |
| `make backup` (`scripts/backup-monitoring.sh`) | Safely stops Grafana & Alertmanager, tars their volumes with `.sha256` checksums, and prunes backups older than 7 days |
| `make test-alert` (`scripts/test-alerts.sh --fire`) | Sends a synthetic 5-minute `HomelabTestAlert` to Alertmanager to verify routing and webhook delivery |
| `make validate` / `make test-rules` | Checks `docker compose config`, dashboard JSONs, `prometheus.yml`, `alertmanager.yml`, and runs `promtool` unit tests |
| `make reload` | Hot-reloads Prometheus config and alert rules via `/-/reload` without restarting the container |

Run `make help` to see all shortcuts (including `up`, `down`, `ps`, `logs`, and `restart`).

## Documentation

- [Architecture & Network Layout](docs/architecture.md) — service topology, port allocations, and design choices
- [Grafana Setup & Backup SOP](docs/sops/grafana-setup-and-backup.md) — first-time login, password rotation, exporting dashboards, and manual DB backups
- [Lab Journal](docs/lab-journal.md) — day-by-day build notes, things that tripped me up, and fixes

## License

MIT — see [LICENSE](LICENSE).
