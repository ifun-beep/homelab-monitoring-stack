# Lab Journal

A running log of what I built each day, small issues I ran into, and decisions I made along the way. Keeping notes like this has saved me a ton of time whenever I come back to a server months later and wonder *"why did I set that flag?"*

---

## Day 1 — Core Metrics Collection (Prometheus + Node Exporter + cAdvisor)

**Goal:** Get a clean, reproducible Docker Compose foundation collecting host and container metrics without exposing unnecessary ports.

### What I Did
- Set up the repository structure and created `.env.example` so host-specific settings (timezone, retention, bind address) stay out of `docker-compose.yml`.
- Configured `prometheus/prometheus.yml` with three initial scrape jobs: `prometheus` (self-monitoring), `node-exporter` (host OS metrics), and `cadvisor` (Docker container metrics).
- Enabled `--web.enable-lifecycle` on Prometheus so later on I can reload `prometheus.yml` with `curl -X POST http://127.0.0.1:9090/-/reload` instead of restarting the container every time I tweak an alert rule.
- Added a Docker healthcheck to Prometheus pointing at `/-/healthy`.

### Things That Tripped Me Up / Notes
- **Node Exporter filesystem exclusion regex in Compose:** In `docker-compose.yml`, a single `$` gets treated as an environment variable interpolation by Docker Compose. I had to escape it as `$$` inside `--collector.filesystem.mount-points-exclude=^/(sys|proc|dev|host|etc)($$|/)`, otherwise `docker compose config` warns about an unset variable and breaks the regex.
- **Host vs. container root filesystem:** If you forget to mount `/:/rootfs:ro` and pass `--path.rootfs=/rootfs` to `node-exporter`, disk usage metrics only reflect the container's overlay filesystem instead of the actual host disks.
- **cAdvisor scrape interval:** Dropped cAdvisor's `scrape_interval` to `30s` instead of `15s`. cAdvisor exports a lot of per-container series and on a small lab box `30s` is plenty granular while keeping Prometheus memory usage noticeably lower.

### Next Up (Day 2)
- Add Grafana to the stack with automated provisioning (datasource + dashboards loaded from files instead of manual UI clicking).
- Build a clean Host Overview dashboard covering CPU, RAM, disk usage, load average, and container resource consumption.

---

## Day 2 — Grafana Provisioning & Host Overview Dashboard

**Goal:** Add Grafana to the stack with zero manual UI setup required on a fresh deploy, and document the day-to-day admin workflow in an SOP.

### What I Did
- Added `grafana/grafana:11.4.0` to `docker-compose.yml`, wired to wait on `prometheus` (`condition: service_healthy`) and bound to `127.0.0.1:3000`.
- Disabled public sign-ups (`GF_USERS_ALLOW_SIGN_UP=false`) and telemetry/update checks via environment variables.
- Added provisioned datasource config (`grafana/provisioning/datasources/prometheus.yml`) with an explicit `uid: prometheus` and file-based dashboard provider (`grafana/provisioning/dashboards/dashboards.yml`).
- Built `grafana/dashboards/homelab-host-overview.json` covering host uptime, CPU %, memory %, root disk %, load average, physical NIC traffic, per-container CPU & memory working set, and a live Prometheus target health strip.
- Wrote `docs/sops/grafana-setup-and-backup.md` covering SSH tunnel access, admin password rotation, exporting UI edits back to Git, and safe SQLite DB backups.

### Things That Tripped Me Up / Notes
- **Explicit datasource UID matters:** If you omit `uid: prometheus` in the datasource provisioning YAML, Grafana generates a random UID on every fresh install, which makes provisioned dashboard JSON fail with *"Datasource not found"*. Setting `uid: prometheus` in both the datasource YAML and every panel fixes that permanently.
- **Filtering out Docker virtual interfaces:** On a Docker host, `node_network_receive_bytes_total` includes every `veth*`, `docker0`, and `br-*` bridge interface, which double-counts container traffic. Filtering with `device!~"lo|veth.*|docker.*|br-.*"` keeps the network graph focused on actual physical NICs.
- **Container memory metric choice:** Used `container_memory_working_set_bytes` instead of `container_memory_usage_bytes` because `usage_bytes` includes reclaimable page cache and makes containers look like they're about to OOM when they're actually fine.
- **Admin password env var behavior:** Documented in the SOP that `GF_SECURITY_ADMIN_PASSWORD` only applies on first DB initialization — rotating it later requires `grafana cli admin reset-admin-password` or the UI.

### Next Up (Day 3)
- Add Prometheus Blackbox Exporter to probe external/internal HTTP(S) endpoints, TCP ports, ICMP ping, and SSL certificate expiry.
- Build a second Grafana dashboard for Network & Endpoint uptime/latency.

---

## Day 3 — Network & Endpoint Probing (Blackbox Exporter + Dashboard)

**Goal:** Monitor whether internal services and external endpoints are actually reachable from the outside (HTTP, TCP, ICMP, and SSL cert expiry), not just whether the containers happen to be running.

### What I Did
- Added `prom/blackbox-exporter:v0.25.0` to `docker-compose.yml` on the internal `monitoring-net` bridge (no host port exposed) with `cap_add: [NET_RAW]` and a `/health` healthcheck.
- Created `blackbox/blackbox.yml` with four probe modules: `http_2xx` (general HTTP/HTTPS reachability), `https_2xx_tls` (strict HTTPS + SSL cert expiry checks), `tcp_connect` (raw port checks), and `icmp` (ping).
- Wired five new jobs into `prometheus/prometheus.yml`: a self-scrape for `blackbox-exporter` plus `blackbox-http`, `blackbox-ssl`, `blackbox-tcp`, and `blackbox-icmp` using the standard `__param_target` relabeling pattern.
- Built `grafana/dashboards/homelab-network-endpoints.json` (`Homelab Network & Endpoints`) showing passing/failing probe counts, soonest SSL cert expiry, average latency, an UP/DOWN endpoint grid, SSL days-remaining bar gauge, HTTP/ICMP/TCP latency graphs, and an HTTP phase breakdown (DNS, connect, TLS, processing).

### Things That Tripped Me Up / Notes
- **ICMP needs `NET_RAW` in Docker:** Without `cap_add: [NET_RAW]` on the Blackbox Exporter container, `icmp` probes fail with a permission error when trying to open raw sockets. Adding just `NET_RAW` (instead of running the whole container `privileged: true`) keeps the blast radius small.
- **Forcing IPv4 (`preferred_ip_protocol: "ip4"`):** Default Docker bridge networks don't have IPv6 routing enabled. If you leave IP protocol detection on default (`ip6`), probes to dual-stack hosts like Cloudflare or GitHub can time out trying IPv6 first. Setting `preferred_ip_protocol: "ip4"` avoids flaky false alarms.
- **Healthcheck path difference:** Prometheus uses `/-/healthy`, Grafana uses `/api/health`, and Blackbox Exporter uses `/health`. Easy to copy-paste the wrong one and wonder why the container stays `unhealthy`.
- **Separate SSL job:** Splitting `blackbox-ssl` onto a `60s` scrape interval keeps TLS cert expiry tracking clean on the dashboard without duplicating every HTTP probe target.

### Next Up (Day 4)
- Add Alertmanager to the stack and wire up `alerting` + `rule_files` in `prometheus/prometheus.yml`.
- Write practical alert rules for host resources, container restarts, down endpoints, and expiring SSL certs, plus Prometheus `promtool` unit tests.

---

## Day 4 — Alertmanager, Practical Alert Rules & Unit Tests

**Goal:** Turn raw metrics and probes into actionable alerts with sane thresholds, low alert fatigue, and `promtool` unit tests you can run before rolling changes out.

### What I Did
- Added `prom/alertmanager:v0.27.0` to `docker-compose.yml` bound to `127.0.0.1:9093` with a `homelab-alertmanager-data` volume and a `/-/healthy` healthcheck, and added `ALERTMANAGER_PORT=9093` to `.env.example`.
- Created `alertmanager/alertmanager.yml` with separate `warning` (`6h` repeat) and `critical` (`1h` repeat, faster `10s` group wait) routes, plus inhibition rules to quiet duplicate warnings.
- Wired `alerting`, `rule_files: ["/etc/prometheus/alerts/*.yml"]`, and an `alertmanager` self-scrape job into `prometheus/prometheus.yml`, and mounted `./prometheus/alerts` read-only into Prometheus.
- Wrote 14 alert rules split across `prometheus/alerts/host.yml` (targets, CPU, RAM, disk, 24h fill prediction), `prometheus/alerts/containers.yml` (memory limit %, CPU, restart loops), and `prometheus/alerts/network.yml` (failed probes, slow HTTP, SSL expiry at 30d and 7d).
- Added `prometheus/tests/alerts_test.yml` with 9 `promtool test rules` cases covering blip filtering, `tmpfs` exclusions, unlimited containers, restart loops, down endpoints, and SSL expiry thresholds.

### Things That Tripped Me Up / Notes
- **Alertmanager doesn't expand `${ENV}` variables:** Unlike Docker Compose, Alertmanager treats `${WEBHOOK_URL}` as a literal string and fails startup validation on invalid URLs. Left the webhook/Discord blocks commented out so the stack boots cleanly out of the box and you can paste real URLs into a local override or run `envsubst` when deploying.
- **Containers without memory limits report `0`:** cAdvisor emits `container_spec_memory_limit_bytes == 0` when a container has no `--memory` cap. Adding `and container_spec_memory_limit_bytes{name!=""} > 0` stops `ContainerHighMemory` from dividing by zero or firing bogus alerts.
- **Stopping warning noise with a shared `resource` label:** Tagging every rule with `resource` (`cpu`, `memory`, `disk`, `ssl`, etc.) lets Alertmanager inhibit `HostHighMemoryUsage` when `HostMemoryCritical` is already firing for the same host — and muting warnings on `TargetDown` keeps one unplugged box from spamming half a dozen follow-on alerts.
- **`promtool test rules` clock starts at epoch `0`:** When testing `time()`-based expressions like `SslCertExpiringSoon`, `eval_time: 12m` means `time() == 720`, so test cert timestamps have to be written relative to that (e.g., `20 * 86400 + 720 = 1728720` for 20 days left).

### Next Up (Day 5)
- Build practical Bash and Python sysadmin scripts (`lab-healthcheck.sh`, `check-ssl-certs.py`, `backup-monitoring.sh`, `test-alerts.sh`) and a handy `Makefile`.

---

## Day 5 — Sysadmin Diagnostic Scripts & Makefile

**Goal:** Cut down on typing long `docker compose` / `curl` commands every morning by wrapping health checks, SSL checks, backups, and alert smoke tests into small scripts and a `Makefile`.

### What I Did
- Added `scripts/lab-healthcheck.sh` to check all 6 containers, hit Prometheus/Alertmanager/Grafana health endpoints, query `/api/v1/targets` and `/api/v1/alerts` with `python3` (no `jq` dependency needed), and print a quick host disk/RAM/load snapshot.
- Added `scripts/check-ssl-certs.py` using only the Python standard library (`ssl`, `socket`, `datetime`, `urllib.parse`). By default it parses the `https://` targets straight out of the `blackbox-ssl` job in `prometheus/prometheus.yml` so endpoints don't have to be listed in two places, and returns Nagios-style exit codes (`0` OK, `1` warn, `2` crit/error) plus an optional `--json` flag.
- Added `scripts/backup-monitoring.sh` to archive `homelab-grafana-data` and `homelab-alertmanager-data` with `sha256sum` files and 7-day retention pruning (skipping `homelab-prometheus-data` unless `--include-prometheus` is passed). Added an `EXIT` trap so stopped containers always get started back up even if `tar` fails mid-run.
- Added `scripts/test-alerts.sh` to run `promtool` / `amtool` validation (falling back to the pinned Docker images when local binaries aren't installed) and optionally fire a synthetic `HomelabTestAlert` with a 5-minute `endsAt` auto-resolve window.
- Added a root `Makefile` with `make help`, `up`, `down`, `ps`, `logs`, `validate`, `test-rules`, `reload`, `health`, `ssl-check`, `backup`, and `test-alert`.
- Updated `docs/sops/grafana-setup-and-backup.md` to point to `make backup` / `scripts/backup-monitoring.sh`.

### Things That Tripped Me Up / Notes
- **Leaving Grafana stopped if a backup fails:** In the Day 2 manual SOP, if `tar` errored out or someone hit Ctrl+C halfway through, Grafana stayed stopped. Using `STOPPED_SERVICES=()` with `trap restart_stopped_services EXIT` in `backup-monitoring.sh` guarantees stopped containers come back up on any exit.
- **Avoiding extra CLI dependencies on a fresh Ubuntu box:** Ubuntu 24.04 ships with `python3` out of the box, whereas `jq` often isn't installed yet. Using inline `python3` for JSON parsing in `lab-healthcheck.sh` and pure-stdlib parsing in `check-ssl-certs.py` means all four scripts work without needing `pip install` or `apt install jq`.
- **Making `test-alerts.sh --fire` safe to repeat:** Sending a test alert without `endsAt` leaves it firing in Alertmanager until you manually resolve it or wait out `resolve_timeout`. Setting `endsAt` to 5 minutes ahead lets you verify Discord/ntfy/UI routing and walk away cleanly.

### Next Up (Day 6)
- Write incident response runbooks under `docs/runbooks/`, add a realistic simulated disk-full postmortem, and set up a GitHub Actions workflow to validate configs on every push.
