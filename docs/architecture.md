# Architecture & Network Layout

This document tracks how the services fit together, which ports are used, and why the stack is wired up the way it is. I'll keep updating it as scripts, runbooks, and CI checks land over the next few days.

## High-Level Data Flow (Day 4)

```mermaid
flowchart LR
    Host["Linux Host (/proc, /sys, /rootfs)"] --> NodeExp["node-exporter :9100"]
    Docker["Docker Engine (/var/lib/docker)"] --> cAdvisor["cadvisor :8080"]
    Targets["HTTP(S) / TCP / ICMP Targets"] <-->|"Active probes"| Blackbox["blackbox-exporter :9115"]

    subgraph DockerNet["Docker Bridge: homelab-monitoring-net"]
        NodeExp -->|"HTTP /metrics (15s)"| Prom["Prometheus :9090"]
        cAdvisor -->|"HTTP /metrics (30s)"| Prom
        Blackbox -->|"HTTP /probe (30s-60s)"| Prom
        Prom -->|"Firing alerts"| AM["Alertmanager :9093"]
        Grafana["Grafana :3000"] -->|"PromQL queries"| Prom
    end

    Prom --> PromVol[("Volume: homelab-prometheus-data")]
    AM --> AMVol[("Volume: homelab-alertmanager-data")]
    AM -.->|"Optional webhook / SMTP"| Notify["Discord / Slack / ntfy / Email"]
    Grafana --> GrafVol[("Volume: homelab-grafana-data")]
    Admin["Admin Workstation (SSH Tunnel / Localhost)"] -->|"127.0.0.1:9090"| Prom
    Admin -->|"127.0.0.1:9093"| AM
    Admin -->|"127.0.0.1:3000"| Grafana
```

## Port & Network Allocation

| Component | Container Name | Internal Port | Host Binding | Protocol | Notes |
| :--- | :--- | :---: | :--- | :---: | :--- |
| Prometheus | `homelab-prometheus` | `9090` | `127.0.0.1:9090` | HTTP | Web UI, PromQL API, and alert rule evaluation; `--web.enable-lifecycle` enabled |
| Alertmanager | `homelab-alertmanager` | `9093` | `127.0.0.1:9093` | HTTP | Groups, inhibits, and routes alerts; runs clean in `local-only` mode by default |
| Grafana | `homelab-grafana` | `3000` | `127.0.0.1:3000` | HTTP | Dashboards UI; datasource and dashboards auto-provisioned from Git |
| Node Exporter | `homelab-node-exporter` | `9100` | None | HTTP | Scraped internally over `homelab-monitoring-net` |
| cAdvisor | `homelab-cadvisor` | `8080` | None | HTTP | Scraped internally; `30s` interval to keep overhead low |
| Blackbox Exporter | `homelab-blackbox-exporter` | `9115` | None | HTTP / ICMP | Scraped internally; granted `NET_RAW` so ICMP ping probes work |

## Design Decisions

1. **Pinned image tags instead of `:latest`**
   Using `:latest` is fine for a quick test, but it's a classic way to wake up to a broken stack after a routine pull. Pinning exact versions (`v2.55.1`, `v0.27.0`, `11.4.0`, `v1.8.2`, `v0.49.1`, `v0.25.0`) makes upgrades deliberate and rollback straightforward.

2. **Internal-only exporters**
   Node Exporter and cAdvisor don't have authentication out of the box. Rather than exposing `:9100` and `:8080` on the host's LAN interface, they only listen inside the `homelab-monitoring-net` bridge network where Prometheus can reach them by service name.

3. **Bind to `127.0.0.1` by default**
   Even on a home network, I prefer keeping admin/monitoring ports bound to loopback until I put them behind Tailscale, an SSH tunnel, or a reverse proxy with auth. Anyone who wants LAN access can change `BIND_ADDRESS` in `.env`.

4. **15-day TSDB retention**
   For a single home lab server, 15 days of 15-second scrapes is plenty for spotting trends (like a slow disk-space leak or nightly backup spike) without eating gigabytes of SSD space.

5. **Read-only host mounts**
   `node-exporter` and `cadvisor` mount host paths (`/`, `/proc`, `/sys`, `/var/lib/docker`) with `:ro` so the monitoring containers can read metrics without being able to modify host files.

6. **Provisioned Grafana datasources & dashboards-as-code**
   Instead of manually clicking through Grafana's UI to add Prometheus and import dashboards, everything under `grafana/provisioning/` and `grafana/dashboards/` is mounted read-only. If I wipe the host or move to a new VM, `docker compose up -d` brings the exact same dashboards back in seconds.

7. **Split alert rules, inhibition labels, and `promtool` unit tests**
   Rules live in three focused files under `prometheus/rules/` (`host-alerts.yml`, `container-alerts.yml`, `network-alerts.yml`) so they're easy to read and tweak. Every rule carries `severity`, `category`, and `resource` labels — that lets Alertmanager cleanly mute warning alerts when a critical alert fires for the exact same `resource` and `instance` (for example, hiding `HostDiskSpaceWarning` once `HostDiskSpaceCritical` kicks in). Unit tests in `prometheus/tests/alert-rules.test.yml` catch broken PromQL or sloppy `for:` windows before anything gets deployed.
