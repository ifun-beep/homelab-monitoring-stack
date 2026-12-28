# SOP: Grafana Setup, Dashboard Workflow & Manual Backup

**Applies to:** `homelab-grafana` (`grafana/grafana:11.4.0`)  
**Last updated:** Day 2  
**Owner:** Homelab Admin

This is the standard procedure for accessing Grafana, rotating credentials, saving UI dashboard edits back to Git, and taking a quick manual backup of the Grafana database.

---

## 1. Accessing Grafana Safely

Grafana binds to `127.0.0.1:3000` by default so it isn't exposed on the LAN before firewall rules or a reverse proxy are set up.

If you're working from another machine, forward port `3000` over SSH:

```bash
ssh -L 3000:127.0.0.1:3000 user@your-lab-server
```

Then open `http://localhost:3000` and sign in with the `GRAFANA_ADMIN_USER` and `GRAFANA_ADMIN_PASSWORD` set in your local `.env`.

Verify the provisioned datasource:
1. Go to **Connections → Data sources → Prometheus**.
2. Scroll down and click **Save & test** — it should report `Successfully queried the Prometheus API`.

---

## 2. Rotating the Admin Password

> **Important gotcha:** `GF_SECURITY_ADMIN_PASSWORD` in `.env` is only read when Grafana initializes a fresh `grafana.db` for the first time. Changing `.env` later and restarting the container will **not** change an existing admin password.

To rotate or reset the admin password on an existing instance:

```bash
# Option A: Reset via Grafana CLI inside the running container
docker exec -it homelab-grafana grafana cli admin reset-admin-password 'your-new-strong-password'
```

Or change it in the UI under **Profile → Change Password**, then update your password manager (and `.env` if you want fresh rebuilds to match).

---

## 3. Saving Dashboard Changes Back to Git

Dashboards in `grafana/dashboards/` are loaded automatically by `grafana/provisioning/dashboards/dashboards.yml` into the **Homelab** folder.

Because `allowUiUpdates: true` is enabled, you can tweak panels in the browser while experimenting, but those edits only live in Grafana's SQLite database until you export them:

1. Open the dashboard you edited and click the **Share / Export** icon (or **Dashboard settings → JSON Model**).
2. Choose **Export → Save to file** (or copy the JSON model).
3. Replace the matching file in `grafana/dashboards/` (for example, `grafana/dashboards/homelab-host-overview.json`).
4. Validate the JSON before committing:
   ```bash
   python3 -m json.tool grafana/dashboards/homelab-host-overview.json > /dev/null && echo "Valid JSON"
   ```
5. Commit the updated JSON so a full stack rebuild brings your changes back automatically.

---

## 4. Manual Backup & Restore of `grafana.db`

Even though datasources and dashboards are version-controlled in Git, Grafana's internal SQLite database (`grafana.db`) still stores user accounts, preferences, and any unexported ad-hoc dashboards.

### Take a Manual Backup

```bash
mkdir -p backups
docker compose stop grafana
docker run --rm \
  -v homelab-grafana-data:/data:ro \
  -v "$(pwd)/backups:/backup" \
  alpine:3.20 tar czf "/backup/grafana-data-$(date +%F).tar.gz" -C /data .
docker compose start grafana
```

Stopping Grafana briefly before archiving avoids copying a half-written SQLite WAL file. To automate this with SHA-256 checksums and 7-day retention (for both Grafana and Alertmanager), run:

```bash
make backup
# or directly:
./scripts/backup-monitoring.sh
```

### Restore From Backup

```bash
docker compose stop grafana
docker run --rm \
  -v homelab-grafana-data:/data \
  -v "$(pwd)/backups:/backup:ro" \
  alpine:3.20 sh -c "rm -rf /data/* && tar xzf /backup/grafana-data-YYYY-MM-DD.tar.gz -C /data"
docker compose start grafana
```

After starting Grafana, check container health:

```bash
docker inspect --format='{{.State.Health.Status}}' homelab-grafana
```
