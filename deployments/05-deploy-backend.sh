#!/usr/bin/env bash
# Also works when started with "sh script.sh": re-run under bash.
[ -n "${BASH_VERSION:-}" ] || exec bash "$0" "$@"
# Step 5: build the backend image in ACR, then create the backend Container App (or update it if it exists).
# Safe to re-run; run it alone to ship backend changes. Settings come from deploy.env (see deploy.env.example).
source "$(dirname "${BASH_SOURCE[0]}")/config.sh"
require_login
require_resource_group
require_registry
require_env
[[ -f "$BACKEND_DIR/Dockerfile" ]] || die "No Dockerfile in $BACKEND_DIR (set PROJECT_ROOT?)"

acr_build "$BACKEND_IMAGE" "$BACKEND_DIR"
image="$ACR_NAME.azurecr.io/$BACKEND_IMAGE:$IMAGE_TAG"

# ---- Settings ---------------------------------------------------------------
# The LLM settings fall back to backend/.env so you don't have to repeat them.
OPENAI_BASE_URL="${OPENAI_BASE_URL:-$(dotenv_get OPENAI_BASE_URL "$BACKEND_DIR/.env")}"
OPENAI_API_KEY="${OPENAI_API_KEY:-$(dotenv_get OPENAI_API_KEY "$BACKEND_DIR/.env")}"
OPENAI_MODEL="${OPENAI_MODEL:-$(dotenv_get OPENAI_MODEL "$BACKEND_DIR/.env")}"
DOCUMENT_OCR_MODEL="${DOCUMENT_OCR_MODEL:-$(dotenv_get DOCUMENT_OCR_MODEL "$BACKEND_DIR/.env")}"
SEED_USER_ENABLED="${SEED_USER_ENABLED:-true}"
SEED_USER_NAME="${SEED_USER_NAME:-Demo User}"

# internal (default): only the frontend can call it. external: also gets a public https URL.
BACKEND_INGRESS="${BACKEND_INGRESS:-internal}"
case "$BACKEND_INGRESS" in internal|external) ;; *) die "BACKEND_INGRESS must be internal or external" ;; esac

app_exists=false
containerapp_exists "$BACKEND_APP" && app_exists=true
existing_secrets=""
if $app_exists; then
  existing_secrets="$(az_quiet containerapp secret list -n "$BACKEND_APP" -g "$RESOURCE_GROUP" --query '[].name' -o tsv)"
fi
has_secret() { grep -qx "$1" <<<"$existing_secrets"; }

secrets=()   # name=value, written to the app
envs=("DATA_DIR=/app/data" "SEED_USER_ENABLED=$SEED_USER_ENABLED")

# AUTH_SECRET signs login tokens (the backend refuses to start with fewer than 32 characters).
# Keep the one already stored (changing it logs everyone out), unless it is too short.
new_auth_secret() { head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n'; }
if [[ -n "${AUTH_SECRET:-}" ]]; then
  [[ ${#AUTH_SECRET} -ge 32 ]] || die "AUTH_SECRET in deploy.env is ${#AUTH_SECRET} characters; it needs at least 32. Remove the line to have one generated."
  secrets+=("auth-secret=$AUTH_SECRET")
elif ! has_secret auth-secret; then
  secrets+=("auth-secret=$(new_auth_secret)")
else
  stored_len="$(az_quiet containerapp secret show -n "$BACKEND_APP" -g "$RESOURCE_GROUP" --secret-name auth-secret --query "length(value)" -o tsv || true)"
  if [[ "${stored_len:-0}" =~ ^[0-9]+$ && "${stored_len:-0}" -lt 32 ]]; then
    log "Stored auth-secret is only ${stored_len:-0} characters: replacing it with a generated one"
    secrets+=("auth-secret=$(new_auth_secret)")
  fi
fi
envs+=("AUTH_SECRET=secretref:auth-secret")

if [[ "$SEED_USER_ENABLED" == "true" ]]; then
  if [[ -n "${SEED_USER_PASSWORD:-}" ]]; then
    secrets+=("seed-user-password=$SEED_USER_PASSWORD")
  elif ! has_secret seed-user-password; then
    die "Set SEED_USER_PASSWORD (and SEED_USER_EMAIL) in deploy.env: the first login user is created from them."
  fi
  [[ -n "${SEED_USER_EMAIL:-}" ]] || $app_exists || die "Set SEED_USER_EMAIL in deploy.env."
  envs+=("SEED_USER_PASSWORD=secretref:seed-user-password" "SEED_USER_NAME=$SEED_USER_NAME")
  [[ -z "${SEED_USER_EMAIL:-}" ]] || envs+=("SEED_USER_EMAIL=$SEED_USER_EMAIL")
fi

if [[ -n "$OPENAI_API_KEY" ]]; then
  secrets+=("openai-api-key=$OPENAI_API_KEY")
  envs+=("OPENAI_API_KEY=secretref:openai-api-key")
elif has_secret openai-api-key; then
  envs+=("OPENAI_API_KEY=secretref:openai-api-key")
else
  echo "    note: no OPENAI_API_KEY, so the AI features will not work."
fi
[[ -z "$OPENAI_BASE_URL" ]] || envs+=("OPENAI_BASE_URL=$OPENAI_BASE_URL")
[[ -z "$OPENAI_MODEL" ]] || envs+=("OPENAI_MODEL=$OPENAI_MODEL")
[[ -z "$DOCUMENT_OCR_MODEL" ]] || envs+=("DOCUMENT_OCR_MODEL=$DOCUMENT_OCR_MODEL")

# Optional external database, e.g. postgresql+psycopg://user:pass@host:5432/db (default: SQLite on the container disk).
if [[ -n "${DATABASE_URL:-}" ]]; then
  secrets+=("database-url=$DATABASE_URL")
  envs+=("DATABASE_URL=secretref:database-url")
elif has_secret database-url; then
  envs+=("DATABASE_URL=secretref:database-url")
fi

# Anything else the backend reads (see backend/.env.example), as space-separated KEY=VALUE pairs.
# shellcheck disable=SC2206
extra=(${BACKEND_EXTRA_ENV:-})
[[ ${#extra[@]} -eq 0 ]] || envs+=("${extra[@]}")

# ---- Create or update -------------------------------------------------------
log "Backend app $BACKEND_APP"
if $app_exists; then
  if [[ ${#secrets[@]} -gt 0 ]]; then
    az_retry az containerapp secret set -n "$BACKEND_APP" -g "$RESOURCE_GROUP" --secrets "${secrets[@]}" -o none
  fi
  log "Exists: deploying $image as a new revision"
  az_retry az containerapp update -n "$BACKEND_APP" -g "$RESOURCE_GROUP" --image "$image" \
    --set-env-vars "${envs[@]}" -o none
else
  acr_user="$(az_quiet acr credential show -n "$ACR_NAME" --query username -o tsv)"
  acr_pass="$(az_quiet acr credential show -n "$ACR_NAME" --query 'passwords[0].value' -o tsv)"
  # One replica only: jobs run in memory and the default database is a local SQLite file.
  az_retry az containerapp create -n "$BACKEND_APP" -g "$RESOURCE_GROUP" --environment "$CONTAINERAPPS_ENV" \
    --image "$image" \
    --registry-server "$ACR_NAME.azurecr.io" --registry-username "$acr_user" --registry-password "$acr_pass" \
    --ingress "$BACKEND_INGRESS" --target-port 8000 \
    --cpu "${BACKEND_CPU:-1}" --memory "${BACKEND_MEMORY:-2Gi}" --min-replicas 1 --max-replicas 1 \
    --secrets "${secrets[@]}" --env-vars "${envs[@]}" -o none
fi

# The frontend's nginx reaches the backend over plain http inside the environment.
if [[ "$(az_quiet containerapp ingress show -n "$BACKEND_APP" -g "$RESOURCE_GROUP" --query allowInsecure -o tsv)" == "true" ]]; then
  skip "http on backend internal ingress"
else
  az_retry az containerapp ingress update -n "$BACKEND_APP" -g "$RESOURCE_GROUP" --allow-insecure true -o none
fi

current="$(az_quiet containerapp ingress show -n "$BACKEND_APP" -g "$RESOURCE_GROUP" --query external -o tsv)"
want=false; [[ "$BACKEND_INGRESS" == "external" ]] && want=true
if [[ "$current" == "$want" ]]; then
  skip "ingress already $BACKEND_INGRESS"
else
  log "Switching backend ingress to $BACKEND_INGRESS"
  az_retry az containerapp ingress update -n "$BACKEND_APP" -g "$RESOURCE_GROUP" --type "$BACKEND_INGRESS" -o none
fi

if [[ "$BACKEND_INGRESS" == "external" ]]; then
  fqdn="$(az_quiet containerapp show -n "$BACKEND_APP" -g "$RESOURCE_GROUP" --query properties.configuration.ingress.fqdn -o tsv)"
  log "Backend ready (PUBLIC): https://$fqdn   docs: https://$fqdn/docs"
else
  log "Backend ready (internal only): http://$BACKEND_APP"
fi
