# AtmosMonitor — Infrastructure (Kubernetes on Azure)

Deployment of AtmosMonitor on **Azure Kubernetes Service (AKS)**. Contents:
- Kubernetes manifests, assembled with Kustomize, which is built into `kubectl`;
- `az` CLI scripts that create the cluster;
- a GitHub Actions deploy workflow;
- a Docker Compose file for running everything without Kubernetes;
- k6 load tests.

| Repository | Image(s) |
|---|---|
| [atmosmonitor-frontend](https://github.com/Hancie123/atmosmonitor-frontend) | `atmos-frontend` |
| [atmosmonitor](https://github.com/Hancie123/atmosmonitor) (backend) | `atmosmonitor` |
| [atmosmonitor-services](https://github.com/Hancie123/atmosmonitor-services) | `atmos-gateway`, `atmos-ingestion`, `atmos-processor`, `atmos-alerts` |
| **atmosmonitor-infra** (this) | deploys all of the above |
| [atmosmonitor-firmware](https://github.com/Hancie123/atmosmonitor-firmware) | ESP32 firmware (talks to the gateway) |

Each application repository builds and publishes its own images to GHCR. This repository only **deploys** them, by image tag.

## Architecture on the cluster

```
Internet ──▶ Azure Load Balancer ──▶ caddy (HTTPS, Let's Encrypt, https://<label>.<region>.cloudapp.azure.com)
                                        │
                                        ▼
                                     Service gateway (ClusterIP)
                                        │  nginx routing
              ┌─────────────────────────┼──────────────────────────┬──────────────────────────┐
              ▼ everything else         ▼ /api/*, /sanctum/*       ▼ /api/v1/telemetry,device  ✕ /api/internal/*
        Deployment frontend       Deployment core (+HPA)     Deployment ingestion (+HPA)
        (React SPA, nginx)        (Laravel)                         │
                                    │   ▲                            ▼
                                    │   └────── internal API ── Deployment processor ◀── KEDA (queue length, 0→10)
                                    ▼                                │        ▲
                              StatefulSet mysql ◀── alerts ◀── StatefulSet rabbitmq (telemetry, alerts + DLQs)
                              (atmosmonitor + alerts schemas)

CronJob sync (hourly) · CronJob prune (daily) · Job migrate (every deploy)
```

| Kubernetes object | What it gives the design |
|---|---|
| `Deployment` + `Service` per microservice | Independent deployment, rolling updates, service discovery by DNS |
| `HorizontalPodAutoscaler` (core, ingestion) | Scaling on CPU |
| KEDA `ScaledObject` (processor) | Event-driven scaling on RabbitMQ backlog, **down to zero** (queue-based load levelling) |
| `StatefulSet` + `PersistentVolumeClaim` (MySQL, RabbitMQ) | Stable identity and Azure Disk storage for stateful components |
| `CronJob` (sync, prune) | Cloud-native scheduling instead of an always-on scheduler process |
| `Job` (migrate) | Release step, run on every deploy before traffic shifts |
| `NetworkPolicy` (default deny) | Zero-trust pod-to-pod rules: only the gateway is reachable from outside, and MySQL only from core and alerts |
| `ConfigMap` / `Secret` | 12-factor configuration. Secrets are generated in-cluster and never stored in Git |
| Readiness and liveness probes | Traffic goes only to ready pods. Hung pods restart automatically |
| `securityContext` | Non-root containers, no privilege escalation, read-only root filesystem for the NestJS services |
| TLS edge (Caddy, Azure overlay) | HTTPS with automatic Let's Encrypt certificates, HSTS, HTTP → HTTPS redirect. `externalTrafficPolicy: Local` keeps real client IPs for the gateway's rate limit |

```
k8s/
  base/                 every workload, shared by all environments
  components/keda/      ScaledObject for the processor (needs KEDA)
  overlays/local/       Docker Desktop Kubernetes: local images, gateway on localhost:8080
  overlays/azure/       AKS: GHCR images, KEDA, Azure load balancer settings
  jobs/migrate.yaml     release job, run by scripts/deploy.sh
scripts/
  aks-create.sh         create the cluster (az CLI)
  deploy.sh             secrets, image tag, apply, migrations, rollout checks
  aks-delete.sh         delete everything
```

## Deploy to Azure (AKS)

You need the [Azure CLI](https://learn.microsoft.com/cli/azure/install-azure-cli) and `kubectl` (`az aks install-cli`).

**1. Publish the images.** Push to `main` in the frontend, backend and services repositories. Their CI pushes `ghcr.io/hancie123/<image>:latest` and `:sha-<commit>`. In GitHub → Packages, make the six packages **public**, or later pass `GHCR_TOKEN` (a token with `read:packages`).

**2. Create the cluster (one-time, 5–10 minutes):**

```bash
az login
scripts/aks-create.sh                     # defaults: westeurope, 2 × Standard_B2s nodes, autoscaling 1-3
```

This creates:
- a Free-tier AKS control plane;
- Azure CNI overlay with Cilium, which enforces the NetworkPolicies;
- the **KEDA add-on**;
- managed identity.

**3. Deploy:**

```bash
DNS_LABEL=atmos-<yourname> LOCATION=westeurope scripts/deploy.sh azure     # or: make aks-deploy DNS_LABEL=...
kubectl -n atmosmonitor exec -it deploy/core -- php artisan atmos:admin you@example.com
```

The site is served at `https://atmos-<yourname>.westeurope.cloudapp.azure.com`. **Caddy** obtains a free Let's Encrypt certificate for that name on first start and renews it automatically. Plain HTTP redirects to HTTPS, except the device API (`/api/v1/telemetry`, `/api/v1/device`), which stays reachable over HTTP for existing ESP32 firmware. Point the firmware's `ATMOS_API_URL` at the same host.

The first deploy generates `atmos-secrets` inside the cluster: APP_KEY, the database and RabbitMQ passwords, and the internal token. Later deploys keep it, because the database volumes depend on those passwords.

**4. Watch it work:**

```bash
make aks-status                                   # pods, services, HPAs, the KEDA ScaledObject, CronJobs
kubectl -n atmosmonitor logs -f deploy/processor
make loadtest URL=https://atmos-<yourname>.westeurope.cloudapp.azure.com RPS=200
kubectl -n atmosmonitor get pods -w               # the processor scales out as the queue grows
```

**5. Stop paying when you are done:**

```bash
scripts/aks-delete.sh                             # deletes the resource group, cluster, disks and IP
# or pause it: az aks stop -g rg-atmosmonitor -n aks-atmosmonitor   (then az aks start)
```

### Deploy from GitHub Actions

[deploy-aks.yml](.github/workflows/deploy-aks.yml) is a manual workflow: Actions → **Deploy (Azure Kubernetes Service)** → image tag. It logs in with **OIDC** (no stored passwords), runs `scripts/deploy.sh azure <tag>` and smoke-tests `/health` and `/`.

One-time setup:
- **Secrets:** `AZURE_CLIENT_ID`, `AZURE_TENANT_ID`, `AZURE_SUBSCRIPTION_ID`. The client ID is from an app registration with a federated credential for this repository's `azure` environment and the *Azure Kubernetes Service Cluster User Role* on the cluster. Optionally add `GHCR_TOKEN` and `ALERT_WEBHOOK_URL`.
- **Variables:** `DNS_LABEL`, plus `AKS_LOCATION`, `AKS_RESOURCE_GROUP` and `AKS_CLUSTER` if you changed the defaults.

## Run on Kubernetes locally (Docker Desktop)

Enable Kubernetes in Docker Desktop, clone the repositories side by side, then:

```bash
kubectl config use-context docker-desktop
make k8s-local                       # docker compose build + scripts/deploy.sh local → http://localhost:8080
```

The local overlay skips KEDA, so the processor stays at one replica.

## Run without Kubernetes (Docker Compose)

```bash
cp .env.example .env                 # fill APP_KEY, passwords and ATMOS_INTERNAL_TOKEN
make up                              # http://localhost:8080; RabbitMQ UI on :15672
make admin EMAIL=you@example.com
```

The images are built from the sibling repositories: `../atmosmonitor`, `../atmosmonitor-frontend` and `../atmosmonitor-services`. If they live elsewhere, change the paths in `.env`.

## Load testing (k6)

```bash
# in the backend repository: create simulated devices and write their tokens here
php artisan atmos:loadtest:devices 200 --output=../atmosmonitor-infra/loadtest/devices.json
# (on AKS: run it in the core pod with kubectl exec, then kubectl cp the file out)

make loadtest URL=http://localhost:8080 RPS=200
```

Compare three setups:
- the monolith (the backend's own `docker-compose.yml`);
- the Compose microservice stack;
- AKS.

Measure p95 latency, throughput, queue depth, time to drain, and the processor's replica count under KEDA.

## Trade-offs (for the report)

| Decision | Why | Production alternative |
|---|---|---|
| MySQL and RabbitMQ run **in the cluster** (StatefulSets on Azure Disk) | One portable set of manifests, everything is Kubernetes, lowest cost | Azure Database for MySQL Flexible Server and Azure Service Bus. The services already support Service Bus (`BROKER_DRIVER=servicebus`) |
| Single MySQL and RabbitMQ replica | Coursework budget | Replicated MySQL (operator or managed) and a RabbitMQ cluster (Cluster Operator) |
| HTTPS by a single Caddy pod (Let's Encrypt, certificates on an Azure Disk) on the Azure DNS label | No domain, no extra cluster add-ons, automatic renewal | Your own domain with Application Gateway for Containers or a Gateway API controller plus cert-manager, multiple replicas, certificates in Key Vault |
| Free-tier control plane, B-series nodes | Cheapest AKS configuration | Standard tier (uptime SLA), separate system and user node pools |
| Shared internal bearer token | Simple, rotatable service-to-service auth | mTLS through a service mesh (Istio add-on) or workload identity |
| Secrets generated into a Kubernetes Secret | No secret ever touches Git or CI logs | Azure Key Vault through the Secrets Store CSI driver |

**Rough cost** (estimate only; check the Azure pricing calculator):
- 2 × Standard_B2s nodes: about $60–70/month running.
- The Free-tier control plane costs nothing.
- Add a few dollars for disks and the public IP.

Stop the cluster (`az aks stop`) or delete it when you are not using it.
