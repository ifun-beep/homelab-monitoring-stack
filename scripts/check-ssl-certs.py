#!/usr/bin/env python3
"""Check TLS certificate expiration directly over TCP/TLS.

By default, pulls HTTPS targets from prometheus/prometheus.yml (the
blackbox-ssl job) so there's only one place to maintain endpoints, or you can
pass explicit host/URL targets on the command line.
"""

from __future__ import annotations

import argparse
import datetime as dt
import json
import re
import socket
import ssl
import sys
from pathlib import Path
from urllib.parse import urlparse


DEFAULT_PROM_CONFIG = Path(__file__).resolve().parent.parent / "prometheus" / "prometheus.yml"


def load_https_targets_from_prometheus(config_path: Path) -> list[str]:
    """Extract https:// targets from the blackbox-ssl job without needing PyYAML."""
    if not config_path.exists():
        return []

    lines = config_path.read_text(encoding="utf-8").splitlines()
    in_ssl_job = False
    targets: list[str] = []

    for line in lines:
        stripped = line.strip()
        if stripped.startswith("- job_name:"):
            in_ssl_job = "blackbox-ssl" in stripped
            continue
        if in_ssl_job:
            match = re.search(r"https://[^\s'\"#]+", stripped)
            if match:
                targets.append(match.group(0))

    return targets


def parse_host_port(target: str) -> tuple[str, int]:
    """Normalize a URL or host[:port] string into (hostname, port)."""
    if "://" in target:
        parsed = urlparse(target)
        host = parsed.hostname or ""
        port = parsed.port or (443 if parsed.scheme == "https" else 80)
        return host, port

    if ":" in target:
        host, port_str = target.rsplit(":", 1)
        return host.strip("[]"), int(port_str)

    return target, 443


def check_cert(target: str, timeout: float) -> dict:
    """Connect to target, verify the cert chain, and compute days until expiry."""
    host, port = parse_host_port(target)
    if not host:
        return {"target": target, "status": "ERROR", "error": "Could not parse hostname"}

    ctx = ssl.create_default_context()
    try:
        with socket.create_connection((host, port), timeout=timeout) as sock:
            with ctx.wrap_socket(sock, server_hostname=host) as tls_sock:
                cert = tls_sock.getpeercert()
    except Exception as exc:
        return {
            "target": target,
            "host": host,
            "port": port,
            "status": "ERROR",
            "error": str(exc),
        }

    not_after_raw = cert.get("notAfter")
    if not not_after_raw:
        return {
            "target": target,
            "host": host,
            "port": port,
            "status": "ERROR",
            "error": "Certificate missing notAfter field",
        }

    # Python's ssl.getpeercert() formats notAfter like 'Jun 12 23:59:59 2027 GMT'
    expires_at = dt.datetime.strptime(not_after_raw, "%b %d %H:%M:%S %Y %Z").replace(
        tzinfo=dt.timezone.utc
    )
    now = dt.datetime.now(dt.timezone.utc)
    days_left = (expires_at - now).total_seconds() / 86400.0

    issuer_parts = dict(item[0] for item in cert.get("issuer", ()))
    issuer = issuer_parts.get("organizationName") or issuer_parts.get("commonName") or "Unknown"

    return {
        "target": target,
        "host": host,
        "port": port,
        "days_left": round(days_left, 1),
        "expires_utc": expires_at.strftime("%Y-%m-%d"),
        "issuer": issuer,
        "status": "OK",
    }


def classify_status(result: dict, warn_days: int, crit_days: int) -> str:
    if result["status"] == "ERROR":
        return "ERROR"
    days = result["days_left"]
    if days < crit_days:
        return "CRIT"
    if days < warn_days:
        return "WARN"
    return "OK"


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Check TLS certificate expiry for homelab or external endpoints."
    )
    parser.add_argument(
        "targets",
        nargs="*",
        help="Hosts or https:// URLs to check (defaults to blackbox-ssl targets in prometheus.yml)",
    )
    parser.add_argument(
        "--config",
        type=Path,
        default=DEFAULT_PROM_CONFIG,
        help=f"Path to prometheus.yml (default: {DEFAULT_PROM_CONFIG})",
    )
    parser.add_argument("--warn-days", type=int, default=30, help="Warning threshold in days (default: 30)")
    parser.add_argument("--crit-days", type=int, default=7, help="Critical threshold in days (default: 7)")
    parser.add_argument("--timeout", type=float, default=5.0, help="Socket/TLS timeout in seconds (default: 5.0)")
    parser.add_argument("--json", action="store_true", help="Print results as JSON")
    args = parser.parse_args()

    targets = args.targets or load_https_targets_from_prometheus(args.config)
    if not targets:
        print("No targets supplied and none found in prometheus.yml.", file=sys.stderr)
        return 2

    results = []
    worst_code = 0

    for target in targets:
        res = check_cert(target, timeout=args.timeout)
        res["status"] = classify_status(res, args.warn_days, args.crit_days)
        results.append(res)

        if res["status"] in ("CRIT", "ERROR"):
            worst_code = max(worst_code, 2)
        elif res["status"] == "WARN":
            worst_code = max(worst_code, 1)

    if args.json:
        print(json.dumps(results, indent=2))
        return worst_code

    print(f"{'STATUS':<7} {'DAYS':>6}  {'EXPIRES':<10}  {'TARGET':<28}  ISSUER / NOTE")
    print("-" * 80)
    for r in results:
        if r["status"] == "ERROR":
            print(f"{'ERROR':<7} {'-':>6}  {'-':<10}  {r['target']:<28}  {r['error']}")
        else:
            print(
                f"{r['status']:<7} {r['days_left']:>6.1f}  {r['expires_utc']:<10}  "
                f"{r['target']:<28}  {r['issuer']}"
            )

    return worst_code


if __name__ == "__main__":
    raise SystemExit(main())
