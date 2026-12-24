#!/usr/bin/env bash
# Also works when started with "sh script.sh": re-run under bash.
[ -n "${BASH_VERSION:-}" ] || exec bash "$0" "$@"
# Step 2: create the Azure Container Registry (if missing). Images are built in it by steps 5 and 6.
source "$(dirname "${BASH_SOURCE[0]}")/config.sh"
require_login
require_resource_group

log "Container registry $ACR_NAME"
if az acr show -n "$ACR_NAME" -g "$RESOURCE_GROUP" -o none 2>/dev/null; then
  skip "$ACR_NAME"
else
  available="$(az_quiet acr check-name -n "$ACR_NAME" --query nameAvailable -o tsv)"
  [[ "$available" == "true" ]] || die "Registry name $ACR_NAME is taken or invalid. Set ACR_NAME in deploy.env (5-50 lowercase letters/digits)."
  az acr create -n "$ACR_NAME" -g "$RESOURCE_GROUP" -l "$LOCATION" --sku Basic -o none
fi

# The container apps pull with the registry's admin account (works with Contributor access only).
if [[ "$(az_quiet acr show -n "$ACR_NAME" -g "$RESOURCE_GROUP" --query adminUserEnabled -o tsv)" == "true" ]]; then
  skip "admin user on $ACR_NAME"
else
  log "Enabling admin user on $ACR_NAME"
  az acr update -n "$ACR_NAME" --admin-enabled true -o none
fi
