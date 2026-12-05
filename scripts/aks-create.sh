#!/usr/bin/env bash
# One-time: create the AKS cluster and point kubectl at it.
#
#   az login
#   scripts/aks-create.sh
#
# Override any default with an environment variable, e.g. LOCATION=uksouth scripts/aks-create.sh
set -euo pipefail

RESOURCE_GROUP="${RESOURCE_GROUP:-rg-atmosmonitor}"
CLUSTER="${CLUSTER:-aks-atmosmonitor}"
LOCATION="${LOCATION:-westeurope}"
NODE_SIZE="${NODE_SIZE:-Standard_B2s}"
NODE_COUNT="${NODE_COUNT:-2}"
MAX_NODES="${MAX_NODES:-3}"

echo "Creating resource group ${RESOURCE_GROUP} in ${LOCATION}..."
az group create --name "$RESOURCE_GROUP" --location "$LOCATION" --tags project=atmosmonitor --output none

# - Free tier control plane (no uptime SLA, no charge for the control plane)
# - Cluster autoscaler adds nodes when pods cannot be scheduled
# - Azure CNI overlay with Cilium enforces the NetworkPolicies in k8s/base
# - The KEDA add-on scales the processor on RabbitMQ queue length
echo "Creating AKS cluster ${CLUSTER} (this takes 5-10 minutes)..."
az aks create \
  --resource-group "$RESOURCE_GROUP" \
  --name "$CLUSTER" \
  --location "$LOCATION" \
  --tier free \
  --node-count "$NODE_COUNT" \
  --node-vm-size "$NODE_SIZE" \
  --enable-cluster-autoscaler \
  --min-count 1 \
  --max-count "$MAX_NODES" \
  --network-plugin azure \
  --network-plugin-mode overlay \
  --network-dataplane cilium \
  --enable-keda \
  --enable-managed-identity \
  --generate-ssh-keys \
  --tags project=atmosmonitor \
  --output none

az aks get-credentials --resource-group "$RESOURCE_GROUP" --name "$CLUSTER" --overwrite-existing
kubectl get nodes

echo
echo "Cluster ready. Deploy with:"
echo "  DNS_LABEL=<unique-name> LOCATION=${LOCATION} scripts/deploy.sh azure"
