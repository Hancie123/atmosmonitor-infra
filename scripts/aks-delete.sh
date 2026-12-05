#!/usr/bin/env bash
# Delete the cluster and everything in its resource group (stops all charges).
set -euo pipefail

RESOURCE_GROUP="${RESOURCE_GROUP:-rg-atmosmonitor}"

read -r -p "Delete resource group ${RESOURCE_GROUP} and everything in it? Type its name to confirm: " answer
[ "$answer" = "$RESOURCE_GROUP" ] || { echo "Aborted."; exit 1; }

az group delete --name "$RESOURCE_GROUP" --yes --no-wait
echo "Deletion started. AKS also removes its node resource group (MC_...)."
