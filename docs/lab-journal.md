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
