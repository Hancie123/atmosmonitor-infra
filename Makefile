.DEFAULT_GOAL := help
COMPOSE := docker compose
NS := atmosmonitor

.PHONY: help up down logs ps admin scale k8s-render k8s-local aks-create aks-deploy aks-status aks-admin aks-delete loadtest

help: ## Show available targets
	@grep -E '^[a-zA-Z0-9_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-12s\033[0m %s\n", $$1, $$2}'

## ---- Docker Compose (no Kubernetes) ----
up: ## Build all images from the sibling repos and start the stack (http://localhost:8080)
	$(COMPOSE) up -d --build

down: ## Stop the stack
	$(COMPOSE) down

logs: ## Tail logs
	$(COMPOSE) logs -f --tail=100

ps: ## Show container status
	$(COMPOSE) ps

admin: ## Create an admin account (make admin EMAIL=you@example.com)
	$(COMPOSE) exec core php artisan atmos:admin $(EMAIL)

scale: ## Scale the queue processor (make scale N=3)
	$(COMPOSE) up -d --scale processor=$(N)

## ---- Kubernetes ----
k8s-render: ## Print the rendered manifests (make k8s-render OVERLAY=azure)
	kubectl kustomize k8s/overlays/$(or $(OVERLAY),azure)

k8s-local: ## Build images with compose, then deploy to Docker Desktop Kubernetes
	$(COMPOSE) build
	scripts/deploy.sh local

aks-create: ## Create the AKS cluster (one-time)
	scripts/aks-create.sh

aks-deploy: ## Deploy to AKS (make aks-deploy DNS_LABEL=atmos-you LOCATION=westeurope TAG=latest)
	DNS_LABEL=$(DNS_LABEL) LOCATION=$(or $(LOCATION),westeurope) scripts/deploy.sh azure $(or $(TAG),latest)

aks-status: ## Pods, services, autoscalers and the KEDA scaler
	kubectl -n $(NS) get pods,svc,hpa,scaledobject,cronjob -o wide

aks-admin: ## Create an admin in the cluster (make aks-admin EMAIL=you@example.com)
	kubectl -n $(NS) exec -it deploy/core -- php artisan atmos:admin $(EMAIL)

aks-delete: ## Delete the AKS cluster and its resource group (stops all charges)
	scripts/aks-delete.sh

loadtest: ## Run the k6 telemetry test (make loadtest URL=http://localhost:8080 RPS=200)
	k6 run -e BASE_URL=$(or $(URL),http://localhost:8080) -e PEAK_RPS=$(or $(RPS),100) loadtest/k6/telemetry.js
