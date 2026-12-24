#!/usr/bin/env bash
# Temporary diagnostic: shows which settings and secrets the backend app has. Names only, never secret values.
[ -n "${BASH_VERSION:-}" ] || exec bash "$0" "$@"
source "$(dirname "${BASH_SOURCE[0]}")/config.sh"
require_login

containerapp_exists "$BACKEND_APP" || die "Backend app $BACKEND_APP does not exist. Run 05-deploy-backend.sh"

log "Environment variables on $BACKEND_APP (secretRef = comes from a secret)"
az containerapp show -n "$BACKEND_APP" -g "$RESOURCE_GROUP" \
  --query "properties.template.containers[0].env[].{name:name, secretRef:secretRef, value:value}" -o table \
  | tr -d '\r'

log "Secret names"
az containerapp secret list -n "$BACKEND_APP" -g "$RESOURCE_GROUP" --query "[].name" -o tsv | tr -d '\r'

log "OpenAI check"
env_names="$(az_quiet containerapp show -n "$BACKEND_APP" -g "$RESOURCE_GROUP" --query "properties.template.containers[0].env[].name" -o tsv)"
for k in OPENAI_API_KEY OPENAI_BASE_URL OPENAI_MODEL; do
  if grep -qx "$k" <<<"$env_names"; then echo "    $k: set"; else echo "    $k: MISSING"; fi
done

log "Stored secret lengths (characters; 0 or empty means the value is blank)"
for sec in openai-api-key auth-secret seed-user-password; do
  len="$(az_quiet containerapp secret show -n "$BACKEND_APP" -g "$RESOURCE_GROUP" --secret-name "$sec" --query "length(value)" -o tsv || true)"
  echo "    $sec: ${len:-unknown}"
done

log "Revisions"
az containerapp revision list -n "$BACKEND_APP" -g "$RESOURCE_GROUP" \
  --query "[].{name:name, active:properties.active, traffic:properties.trafficWeight, state:properties.runningState, created:properties.createdTime}" -o table | tr -d '\r'

log "Last 30 log lines"
az containerapp logs show -n "$BACKEND_APP" -g "$RESOURCE_GROUP" --tail 30 2>/dev/null | tr -d '\r' || echo "    (no logs available)"
