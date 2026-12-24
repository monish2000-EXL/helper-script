#!/usr/bin/env bash
# Also works when started with "sh script.sh": re-run under bash.
[ -n "${BASH_VERSION:-}" ] || exec bash "$0" "$@"
# Step 4: create the Container Apps environment (if missing), wired to the Log Analytics workspace.
source "$(dirname "${BASH_SOURCE[0]}")/config.sh"
require_login
require_resource_group

log "Container Apps environment $CONTAINERAPPS_ENV"
if az containerapp env show -n "$CONTAINERAPPS_ENV" -g "$RESOURCE_GROUP" -o none 2>/dev/null; then
  skip "$CONTAINERAPPS_ENV"
else
  az monitor log-analytics workspace show -n "$LOG_WORKSPACE" -g "$RESOURCE_GROUP" -o none 2>/dev/null \
    || die "Workspace $LOG_WORKSPACE is missing. Run 03-create-log-analytics.sh"
  ws_id="$(az_quiet monitor log-analytics workspace show -n "$LOG_WORKSPACE" -g "$RESOURCE_GROUP" --query customerId -o tsv)"
  ws_key="$(az_quiet monitor log-analytics workspace get-shared-keys -n "$LOG_WORKSPACE" -g "$RESOURCE_GROUP" --query primarySharedKey -o tsv)"
  az containerapp env create -n "$CONTAINERAPPS_ENV" -g "$RESOURCE_GROUP" -l "$LOCATION" \
    --logs-workspace-id "$ws_id" --logs-workspace-key "$ws_key" -o none
fi
