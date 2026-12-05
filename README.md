# AtmosMonitor — Infrastructure

Infrastructure as code and deployment for AtmosMonitor:
- Terraform for **Azure Container Apps** and **AWS ECS Fargate**;
- the GitHub Actions deploy workflows;
- a Docker Compose file that runs the whole system on one machine;
- k6 load tests.

| Repository | Image(s) |
|---|---|
| [atmosmonitor-frontend](https://github.com/Hancie123/atmosmonitor-frontend) | `atmos-frontend` |
| [atmosmonitor](https://github.com/Hancie123/atmosmonitor) (backend) | `atmosmonitor` |
| [atmosmonitor-services](https://github.com/Hancie123/atmosmonitor-services) | `atmos-gateway`, `atmos-ingestion`, `atmos-processor`, `atmos-alerts` |
| **atmosmonitor-infra** (this) | deploys all of the above |
| [atmosmonitor-firmware](https://github.com/Hancie123/atmosmonitor-firmware) | ESP32 firmware (talks to the gateway) |

Each application repository builds and publishes its own images to GHCR. This repository only **deploys** them, by image tag.

## Architecture

```
                    ┌──────────── gateway (nginx on Azure / local, ALB rules on AWS) ────────────┐
 Browser ──HTTPS──▶ │ /api/v1/telemetry, /api/v1/device   → ingestion (NestJS)                   │
 ESP32 ────HTTPS──▶ │ /api/internal/*                     → 404                                  │
                    │ /api/*, /sanctum/*, /up, /health    → core (Laravel backend)               │
                    │ everything else                     → frontend (React SPA, nginx)          │
                    └────────────────────────────────────────────────────────────────────────────┘
 ingestion ──▶ [telemetry queue + DLQ] ──▶ processor ──▶ core ──▶ MySQL (atmosmonitor)
                                              └──▶ [alerts queue + DLQ] ──▶ alerts ──▶ MySQL (alerts)
```

The SPA and the API share one public origin. The admin panel's Sanctum cookie session therefore needs no CORS and no third-party cookies.

## Run everything locally

Clone the repositories side by side:

```
atmosmonitor/              backend
atmosmonitor-frontend/
atmosmonitor-services/
atmosmonitor-infra/        ← run commands here
```

```bash
cp .env.example .env        # fill APP_KEY, passwords and ATMOS_INTERNAL_TOKEN
make up                     # http://localhost:8080 (SPA + API); RabbitMQ UI on :15672
make admin EMAIL=you@example.com
make scale N=3              # three processor replicas competing on one queue
```

If the repositories live elsewhere, change `BACKEND_REPO`, `FRONTEND_REPO` and `SERVICES_REPO` in `.env`.

## Deploy to Azure (Container Apps)

[terraform/azure](terraform/azure) creates:
- a VNet and a Container Apps environment (Consumption plan);
- the apps: `gateway` (the only public HTTPS endpoint), `frontend`, `core`, `ingestion` and `alerts` (internal), and `processor` (no ingress, **KEDA scale-to-zero on queue length**);
- Container Apps Jobs: `migrate`, hourly `sync` and daily `prune`;
- Service Bus (Basic) with `telemetry` and `alerts` queues and built-in DLQs;
- a user-assigned managed identity per service, with queue-scoped roles;
- MySQL Flexible Server (B1ms) on a private subnet, with two databases;
- a Log Analytics workspace.

```bash
az login
cd terraform/azure
cp terraform.tfvars.example terraform.tfvars      # subscription_id, image_registry = ghcr.io/<you>
rm backend.tf                                      # local state for a first try (keep it for CI)
terraform init && terraform apply
$(terraform output -raw migrate_command)           # run migrations
terraform output create_admin_command              # then run the printed command
```

## Deploy to AWS (ECS Fargate)

[terraform/aws](terraform/aws) creates:
- a VPC across 2 AZs;
- an ALB with path routing (the AWS API gateway): API paths go to `core`, device paths to `ingestion`, and everything else to `frontend`;
- an ECS cluster running `frontend`, `core`, `ingestion`, `processor` and `alerts`, connected by **Service Connect**;
- SQS queues with redrive DLQs;
- RDS MySQL 8.4 (`db.t4g.micro`, TLS enforced);
- Secrets Manager and a per-service IAM task role;
- autoscaling: ALB requests for ingestion, CPU for core, **SQS backlog step scaling** for processor;
- DLQ alarms;
- EventBridge Scheduler jobs for `sync` and `prune`.

```bash
aws configure            # or: aws sso login
cd terraform/aws
cp terraform.tfvars.example terraform.tfvars      # image_registry = ghcr.io/<you>
rm backend.tf                                      # local state for a first try (keep it for CI)
terraform init && terraform apply
eval "$(terraform output -raw migrate_command)"    # run migrations as a one-off task
```

## CI/CD

1. Push to `main` in each application repository. Its CI tests the code and publishes images to GHCR, tagged `sha-<commit>` and `latest`. Make the packages public, or set the `REGISTRY_TOKEN` secret here.
2. Here, [ci.yml](.github/workflows/ci.yml) checks `terraform fmt` / `validate` for both clouds and validates the Compose file.
3. From the Actions tab, run **Deploy (Azure Container Apps)** or **Deploy (AWS ECS Fargate)** with an image tag. Both:
   - log in with **OIDC** (no stored cloud keys);
   - run `terraform apply`;
   - run migrations as a release step;
   - smoke-test `/health` (backend) and `/` (frontend).

   Secrets:
   - **Azure:** `AZURE_CLIENT_ID`, `AZURE_TENANT_ID`, `AZURE_SUBSCRIPTION_ID`, `TFSTATE_RESOURCE_GROUP` and `TFSTATE_STORAGE_ACCOUNT`. The app registration needs a federated credential for this repository, and either Owner or Contributor plus User Access Administrator.
   - **AWS:** `AWS_DEPLOY_ROLE_ARN` (an IAM role trusting `token.actions.githubusercontent.com` for this repository) and `TFSTATE_BUCKET`, plus the repository variable `AWS_REGION`.
4. Tear down with the same workflow and `action: destroy`. **Destroy coursework environments when you are not using them.**

## Load testing (k6)

```bash
# in the backend repository: create simulated devices and write their tokens here
php artisan atmos:loadtest:devices 200 --output=../atmosmonitor-infra/loadtest/devices.json

make loadtest URL=http://localhost:8080 RPS=200
```

Run the same test against:
- the monolith (the backend's own `docker-compose.yml`);
- the local microservice stack;
- the Azure deployment;
- the AWS deployment.

Compare p95 latency, throughput, queue depth, time to drain and replica counts.

## Cost and security trade-offs

| Decision | Why | Production alternative |
|---|---|---|
| AWS tasks in public subnets with public IPs (no NAT) | Saves about $32/month per NAT gateway. Security groups only admit the ALB and peer services | Private subnets plus a NAT gateway or VPC endpoints |
| Services use the DB admin login in the cloud | Terraform can't create MySQL users on a private server without a network path | Per-service least-privilege users (done locally in `mysql/init`) |
| Shared DB server, separate schemas | One managed server instead of two | A server per service |
| Shared internal bearer token | Simple, rotatable service-to-service auth | mTLS, or workload-identity tokens |
| Service Bus Basic; KEDA uses a SAS rule | Cheapest tier; KEDA needs the queue's runtime properties | Standard tier plus workload-identity KEDA auth |

Rough idle cost (estimates only; check the pricing calculators):
- **Azure:** about $15–30/month.
- **AWS:** about $50–65/month. On new accounts, RDS and part of the ALB fall in the 12-month free tier.
