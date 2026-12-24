#!/usr/bin/env bash
# Also works when started with "sh script.sh": re-run under bash.
[ -n "${BASH_VERSION:-}" ] || exec bash "$0" "$@"
# Step 3: create the Log Analytics workspace (if missing) that receives the container logs.
source "$(dirname "${BASH_SOURCE[0]}")/config.sh"
require_login
require_resource_group

log "Log Analytics workspace $LOG_WORKSPACE"
if az monitor log-analytics workspace show -n "$LOG_WORKSPACE" -g "$RESOURCE_GROUP" -o none 2>/dev/null; then
  skip "$LOG_WORKSPACE"
else
  az monitor log-analytics workspace create -n "$LOG_WORKSPACE" -g "$RESOURCE_GROUP" -l "$LOCATION" -o none
fi
