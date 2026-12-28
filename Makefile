.PHONY: help up down restart ps logs validate test-rules reload health ssl-check backup test-alert

# Load .env if present so port overrides work for reload/health targets too
ifneq (,$(wildcard .env))
include .env
export
endif

BIND_ADDRESS ?= 127.0.0.1
PROMETHEUS_PORT ?= 9090
PROBE_HOST := $(if $(filter 0.0.0.0,$(BIND_ADDRESS)),127.0.0.1,$(BIND_ADDRESS))

help: ## Show available targets
	@grep -E '^[a-zA-Z0-9_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-14s\033[0m %s\n", $$1, $$2}'

up: ## Start the monitoring stack in the background
	docker compose up -d

down: ## Stop and remove containers (volumes stay intact)
	docker compose down

restart: ## Restart all stack containers
	docker compose restart

ps: ## Show container status
	docker compose ps

logs: ## Tail logs across all services (Ctrl+C to stop)
	docker compose logs -f --tail=50

validate: ## Validate compose file, dashboard JSONs, Prometheus, and Alertmanager configs
	docker compose config --quiet
	@python3 -c 'import glob, json; [json.load(open(p)) for p in glob.glob("grafana/dashboards/*.json")]; print("Grafana dashboards OK")'
	./scripts/test-alerts.sh --rules

test-rules: ## Run Prometheus alert unit tests via promtool
	./scripts/test-alerts.sh --rules

reload: ## Hot-reload Prometheus config & alert rules without restarting
	curl -fsS -X POST "http://$(PROBE_HOST):$(PROMETHEUS_PORT)/-/reload"
	@echo "Prometheus config reloaded."

health: ## Run the morning stack & host health check
	./scripts/lab-healthcheck.sh

ssl-check: ## Check TLS certificate expiration directly from Python
	python3 ./scripts/check-ssl-certs.py

backup: ## Back up Grafana & Alertmanager volumes (7-day retention)
	./scripts/backup-monitoring.sh

test-alert: ## Fire a synthetic 5-minute test alert into Alertmanager
	./scripts/test-alerts.sh --fire
