#!/usr/bin/env bash
# Deploy AtmosMonitor to the cluster kubectl currently points at.
#
#   scripts/deploy.sh local                          # Docker Desktop Kubernetes, images from `docker compose build`
#   DNS_LABEL=atmos-hancie LOCATION=westeurope \
#     scripts/deploy.sh azure [image-tag]            # AKS, images from GHCR (default tag: latest)
#
# Optional environment:
#   GHCR_TOKEN, GHCR_USER   pull secret for private GHCR packages (read:packages)
#   ALERT_WEBHOOK_URL       Slack/Teams/Discord webhook for AQI alerts (stored on first deploy)
set -euo pipefail

cd "$(dirname "$0")/.."

OVERLAY="${1:?usage: scripts/deploy.sh local|azure [image-tag]}"
TAG="${2:-latest}"
NS=atmosmonitor
WORK=k8s/.deploy

case "$OVERLAY" in
  local | azure) ;;
  *) echo "Unknown overlay: ${OVERLAY} (expected local or azure)" >&2; exit 1 ;;
esac

echo "Deploying overlay '${OVERLAY}' to context '$(kubectl config current-context)'"
kubectl apply -f k8s/base/namespace.yaml

# --- Secrets: generated once, then kept (the database volumes depend on them) -----------------
if kubectl -n "$NS" get secret atmos-secrets > /dev/null 2>&1; then
  echo "Secret atmos-secrets exists; keeping it."
else
  echo "Generating secret atmos-secrets..."
  rabbit_password="$(openssl rand -hex 16)"
  args=(
    --from-literal=APP_KEY="base64:$(openssl rand -base64 32)"
    --from-literal=DB_PASSWORD="$(openssl rand -hex 16)"
    --from-literal=DB_ROOT_PASSWORD="$(openssl rand -hex 16)"
    --from-literal=ALERTS_DB_PASSWORD="$(openssl rand -hex 16)"
    --from-literal=ATMOS_INTERNAL_TOKEN="$(openssl rand -hex 32)"
    --from-literal=RABBITMQ_PASSWORD="${rabbit_password}"
    --from-literal=RABBITMQ_URL="amqp://atmos:${rabbit_password}@rabbitmq.${NS}.svc.cluster.local:5672"
  )
  if [ -n "${ALERT_WEBHOOK_URL:-}" ]; then
    args+=(--from-literal=ALERT_WEBHOOK_URL="${ALERT_WEBHOOK_URL}")
  fi
  kubectl -n "$NS" create secret generic atmos-secrets "${args[@]}"
fi

if [ -n "${GHCR_TOKEN:-}" ]; then
  kubectl -n "$NS" create secret docker-registry ghcr \
    --docker-server=ghcr.io --docker-username="${GHCR_USER:-hancie123}" --docker-password="${GHCR_TOKEN}" \
    --dry-run=client -o yaml | kubectl apply -f -
fi

# --- Per-deploy kustomization: overlay + image tag + public hostname ----------------------------
rm -rf "$WORK"
mkdir -p "$WORK"
{
  echo "apiVersion: kustomize.config.k8s.io/v1beta1"
  echo "kind: Kustomization"
  echo "resources:"
  echo "  - ../overlays/${OVERLAY}"
} > "$WORK/kustomization.yaml"

if [ "$OVERLAY" = "azure" ]; then
  : "${DNS_LABEL:?Set DNS_LABEL, a globally unique name for http://<DNS_LABEL>.<LOCATION>.cloudapp.azure.com}"
  : "${LOCATION:?Set LOCATION, the cluster region, e.g. westeurope}"
  HOST="${DNS_LABEL}.${LOCATION}.cloudapp.azure.com"
  PUBLIC_URL="https://${HOST}"

  kubectl -n "$NS" create configmap atmos-public \
    --from-literal=APP_URL="${PUBLIC_URL}" \
    --from-literal=PUBLIC_HOST="${HOST}" \
    --from-literal=SANCTUM_STATEFUL_DOMAINS="${HOST}" \
    --from-literal=SESSION_SECURE_COOKIE="true" \
    --dry-run=client -o yaml | kubectl apply -f -

  # Earlier versions exposed the gateway itself as the public LoadBalancer. Remove that Service so
  # its public IP and DNS label are released for Caddy (it is recreated as an internal ClusterIP).
  if [ "$(kubectl -n "$NS" get service gateway -o jsonpath='{.spec.type}' 2> /dev/null)" = "LoadBalancer" ]; then
    echo "Moving the public endpoint from the gateway to Caddy (HTTPS)..."
    kubectl -n "$NS" delete service gateway --wait=true
  fi

  cat >> "$WORK/kustomization.yaml" <<YAML
images:
  - name: ghcr.io/hancie123/atmosmonitor
    newTag: "${TAG}"
  - name: ghcr.io/hancie123/atmos-frontend
    newTag: "${TAG}"
  - name: ghcr.io/hancie123/atmos-gateway
    newTag: "${TAG}"
  - name: ghcr.io/hancie123/atmos-ingestion
    newTag: "${TAG}"
  - name: ghcr.io/hancie123/atmos-processor
    newTag: "${TAG}"
  - name: ghcr.io/hancie123/atmos-alerts
    newTag: "${TAG}"
patches:
  - target: { kind: Service, name: caddy }
    patch: |
      - op: add
        path: /metadata/annotations
        value:
          service.beta.kubernetes.io/azure-dns-label-name: "${DNS_LABEL}"
YAML
else
  PUBLIC_URL="http://localhost:8080"
fi

kubectl apply -k "$WORK"

# A moving tag such as "latest" does not change the pod spec, so restart to pull the newest images
# and to pick up a changed atmos-public ConfigMap.
if [ "$OVERLAY" = "azure" ] && [ "$TAG" = "latest" ]; then
  kubectl -n "$NS" rollout restart deployment
fi

# --- Release job: migrations with the core image just deployed ----------------------------------
CORE_IMAGE="$(kubectl -n "$NS" get deployment core -o jsonpath='{.spec.template.spec.containers[0].image}')"
echo "Running migrations with ${CORE_IMAGE}..."
kubectl -n "$NS" delete job migrate --ignore-not-found
sed "s|image: IMAGE .*|image: ${CORE_IMAGE}|" k8s/jobs/migrate.yaml | kubectl apply -f -
if ! kubectl -n "$NS" wait --for=condition=complete job/migrate --timeout=600s; then
  kubectl -n "$NS" logs job/migrate --tail=50 || true
  echo "Migrations failed." >&2
  exit 1
fi

# --- Wait for the rollout --------------------------------------------------------------------
workloads=(statefulset/mysql statefulset/rabbitmq deployment/core deployment/ingestion deployment/alerts deployment/frontend deployment/gateway)
if [ "$OVERLAY" = "azure" ]; then
  workloads+=(deployment/caddy)
fi
for workload in "${workloads[@]}"; do
  kubectl -n "$NS" rollout status "$workload" --timeout=300s
done

echo
echo "AtmosMonitor is up at ${PUBLIC_URL}"
if [ "$OVERLAY" = "azure" ]; then
  echo "(The HTTPS certificate is issued within a minute or two of the DNS name pointing at the new IP.)"
fi
echo "Create the first admin:"
echo "  kubectl -n ${NS} exec -it deploy/core -- php artisan atmos:admin you@example.com"
