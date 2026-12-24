#!/usr/bin/env bash
# Also works when started with "sh script.sh": re-run under bash.
[ -n "${BASH_VERSION:-}" ] || exec bash "$0" "$@"
# Step 6: build the frontend image in ACR, then create the frontend Container App (or update it if it exists).
# Needs the backend app from step 5: nginx resolves its name at startup. Safe to re-run.
source "$(dirname "${BASH_SOURCE[0]}")/config.sh"
require_login
require_resource_group
require_registry
require_env
[[ -f "$FRONTEND_DIR/Dockerfile" ]] || die "No Dockerfile in $FRONTEND_DIR (set PROJECT_ROOT?)"
containerapp_exists "$BACKEND_APP" || die "Backend app $BACKEND_APP is missing. Run 05-deploy-backend.sh first."

# Build from a temporary copy so the source folder is never edited. In the copy, nginx must send the
# backend's own Host header: the Container Apps ingress routes by Host and answers 404 for the
# frontend's host name. (Older snapshots of frontend/ still forward $host.)
build_ctx="$(mktemp -d)"
trap 'rm -rf "$build_ctx"' EXIT
tar -C "$FRONTEND_DIR" --exclude=node_modules --exclude=dist --exclude=.git -cf - . | tar -C "$build_ctx" -xf -
tpl="$build_ctx/nginx.conf.template"
[[ -f "$tpl" ]] || die "No nginx.conf.template in $FRONTEND_DIR"
if grep -Eq 'proxy_set_header[[:space:]]+Host[[:space:]]+\$host;' "$tpl"; then
  log "Patching nginx.conf.template in the build copy: Host \$host -> \$proxy_host"
  sed -i -E 's/(proxy_set_header[[:space:]]+Host[[:space:]]+)\$host;/\1$proxy_host;/' "$tpl"
fi
grep -Eq 'proxy_set_header[[:space:]]+Host[[:space:]]+\$proxy_host;' "$tpl" \
  || die "nginx.conf.template has no 'proxy_set_header Host' line to use; check it by hand."

acr_build "$FRONTEND_IMAGE" "$build_ctx"
image="$ACR_NAME.azurecr.io/$FRONTEND_IMAGE:$IMAGE_TAG"
upstream="http://$BACKEND_APP"

log "Frontend app $FRONTEND_APP"
if containerapp_exists "$FRONTEND_APP"; then
  log "Exists: deploying $image as a new revision"
  az_retry az containerapp update -n "$FRONTEND_APP" -g "$RESOURCE_GROUP" --image "$image" \
    --set-env-vars "API_UPSTREAM=$upstream" -o none
else
  acr_user="$(az_quiet acr credential show -n "$ACR_NAME" --query username -o tsv)"
  acr_pass="$(az_quiet acr credential show -n "$ACR_NAME" --query 'passwords[0].value' -o tsv)"
  az_retry az containerapp create -n "$FRONTEND_APP" -g "$RESOURCE_GROUP" --environment "$CONTAINERAPPS_ENV" \
    --image "$image" \
    --registry-server "$ACR_NAME.azurecr.io" --registry-username "$acr_user" --registry-password "$acr_pass" \
    --ingress external --target-port 8080 \
    --cpu 0.5 --memory 1Gi --min-replicas 1 --max-replicas "${FRONTEND_MAX_REPLICAS:-2}" \
    --env-vars "API_UPSTREAM=$upstream" -o none
fi

fqdn="$(az_quiet containerapp show -n "$FRONTEND_APP" -g "$RESOURCE_GROUP" --query properties.configuration.ingress.fqdn -o tsv)"
log "Frontend ready: https://$fqdn"
