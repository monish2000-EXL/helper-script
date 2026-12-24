#!/usr/bin/env bash
# Also works when started with "sh script.sh": re-run under bash.
[ -n "${BASH_VERSION:-}" ] || exec bash "$0" "$@"
# Step 1: prepare the Azure CLI and create the resource group (if missing).
source "$(dirname "${BASH_SOURCE[0]}")/config.sh"
require_login

log "Azure CLI containerapp extension"
if az extension show -n containerapp -o none 2>/dev/null; then
  skip "extension containerapp"
else
  az extension add -n containerapp -y
fi

for ns in Microsoft.App Microsoft.OperationalInsights Microsoft.ContainerRegistry; do
  log "Resource provider $ns"
  state="$(az_quiet provider show -n "$ns" --query registrationState -o tsv || true)"
  if [[ "$state" == "Registered" ]]; then
    skip "$ns"
  else
    az provider register -n "$ns" --wait
  fi
done

log "Resource group $RESOURCE_GROUP ($LOCATION)"
if resource_group_exists; then
  skip "$RESOURCE_GROUP"
else
  az group create -n "$RESOURCE_GROUP" -l "$LOCATION" -o none
fi
