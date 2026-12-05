.DEFAULT_GOAL := help
COMPOSE := docker compose

.PHONY: help up down logs ps admin scale tf-validate tf-fmt loadtest

help: ## Show available targets
	@grep -E '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-12s\033[0m %s\n", $$1, $$2}'

up: ## Build all images from the sibling repos and start the stack (gateway on :8080)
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

tf-fmt: ## Format both Terraform stacks
	terraform fmt -recursive terraform

tf-validate: ## Validate both Terraform stacks
	cd terraform/azure && terraform init -backend=false -input=false && terraform validate
	cd terraform/aws && terraform init -backend=false -input=false && terraform validate

loadtest: ## Run the k6 telemetry test (make loadtest URL=http://localhost:8080 RPS=200)
	k6 run -e BASE_URL=$(or $(URL),http://localhost:8080) -e PEAK_RPS=$(or $(RPS),100) loadtest/k6/telemetry.js
