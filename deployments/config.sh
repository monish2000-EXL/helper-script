#!/usr/bin/env bash
# Shared settings and helpers. Sourced by every script here; not run directly.
# Override any value below in deploy.env (copy deploy.env.example) or as an environment variable.

set -euo pipefail
export MSYS_NO_PATHCONV=1   # Git Bash on Windows: stop it rewriting arguments that start with "/"
export AZURE_CORE_ONLY_SHOW_ERRORS=1

DEPLOY_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# User settings (untracked). Strip CR so a file saved on Windows still works.
if [[ -f "$DEPLOY_DIR/deploy.env" ]]; then
  set -a
  # shellcheck disable=SC1090
  source <(tr -d '\r' < "$DEPLOY_DIR/deploy.env")
  set +a
fi

# Folder that holds backend/ and frontend/ (the repo root).
# Auto-detected: the nearest parent that has backend/Dockerfile and frontend/Dockerfile.
if [[ -z "${PROJECT_ROOT:-}" ]]; then
  _dir="$DEPLOY_DIR"
  while [[ "$_dir" != "/" && -n "$_dir" ]]; do
    if [[ -f "$_dir/backend/Dockerfile" && -f "$_dir/frontend/Dockerfile" ]]; then PROJECT_ROOT="$_dir"; break; fi
    _dir="$(dirname "$_dir")"
  done
  [[ -n "${PROJECT_ROOT:-}" ]] || { echo "ERROR: no folder above $DEPLOY_DIR has backend/ and frontend/. Set PROJECT_ROOT in deploy.env." >&2; exit 1; }
fi
BACKEND_DIR="$PROJECT_ROOT/backend"
FRONTEND_DIR="$PROJECT_ROOT/frontend"

# ---- Azure resource names --------------------------------------------------
# The registry name must be globally unique, so it carries a suffix that is stable per subscription.
# Quiet az for reading values. Retries a few times: the connection to Azure sometimes drops.
az_quiet() {
  local i out
  for i in 1 2 3; do
    if out="$(az "$@" 2>/dev/null)"; then printf '%s\n' "$out" | tr -d '\r'; return 0; fi
    sleep 3
  done
  return 1
}

# Run an az command that changes things, retrying when the network drops (not on real errors).
# If a retry finds the resource already created by the attempt that "failed", that counts as success.
az_retry() {
  local i out retried=0
  for i in 1 2 3 4; do
    if out="$("$@" 2>&1)"; then [[ -z "$out" ]] || printf '%s\n' "$out"; return 0; fi
    if grep -qE 'ConnectionError|RemoteDisconnected|Connection aborted|Connection reset|timed out|Temporary failure' <<<"$out"; then
      printf '    network error, retrying (%s/4)...\n' "$i" >&2
      retried=1; sleep $((i * 5)); continue
    fi
    if [[ $retried -eq 1 ]] && grep -qiE 'already exists|AlreadyExists' <<<"$out"; then
      printf '    the earlier attempt had already created it, continuing\n' >&2; return 0
    fi
    printf '%s\n' "$out" >&2; return 1
  done
  printf '%s\n' "$out" >&2; return 1
}

SUBSCRIPTION_ID="${SUBSCRIPTION_ID:-}"
if [[ -n "$SUBSCRIPTION_ID" ]]; then
  az account set --subscription "$SUBSCRIPTION_ID"
fi
_sub_id="$(az_quiet account show --query id -o tsv || true)"
NAME_SUFFIX="${NAME_SUFFIX:-$(printf '%s' "${_sub_id:-nosub}" | md5sum | cut -c1-6)}"

LOCATION="${LOCATION:-eastus}"
RESOURCE_GROUP="${RESOURCE_GROUP:-rg-claimsiq}"
ACR_NAME="${ACR_NAME:-claimsiq${NAME_SUFFIX}}"
LOG_WORKSPACE="${LOG_WORKSPACE:-log-claimsiq}"
CONTAINERAPPS_ENV="${CONTAINERAPPS_ENV:-cae-claimsiq}"
BACKEND_APP="${BACKEND_APP:-claimsiq-backend}"
FRONTEND_APP="${FRONTEND_APP:-claimsiq-frontend}"
BACKEND_IMAGE="${BACKEND_IMAGE:-claims-backend}"
FRONTEND_IMAGE="${FRONTEND_IMAGE:-claims-frontend}"
# A new tag per run so Container Apps always creates a new revision. Set IMAGE_TAG to redeploy one.
IMAGE_TAG="${IMAGE_TAG:-$(date +%Y%m%d%H%M%S)}"

# ---- Helpers ---------------------------------------------------------------
log()  { printf '==> %s\n' "$*"; }
skip() { printf '    already exists, skipping: %s\n' "$*"; }
die()  { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

require_login() {
  command -v az >/dev/null || die "Azure CLI (az) not found. Install it first."
  az account show -o none 2>/dev/null || die "Not signed in. Run: az login"
  log "Subscription: $(az_quiet account show --query name -o tsv)"
}

# Value of KEY from a dotenv file, or empty. Never prints anything else.
dotenv_get() {
  local key="$1" file="$2"
  [[ -f "$file" ]] || return 0
  grep -E "^${key}=" "$file" | tail -n1 | cut -d= -f2- | tr -d '\r' | sed -E 's/^["'\'']|["'\'']$//g' || true
}

resource_group_exists() { [[ "$(az_quiet group exists -n "$RESOURCE_GROUP")" == "true" ]]; }
require_resource_group() { resource_group_exists || die "Resource group $RESOURCE_GROUP is missing. Run 01-create-resource-group.sh"; }
# true if the app exists, false only when Azure says it is not found; a network error is retried, never read as "missing".
containerapp_exists() {
  local i out
  for i in 1 2 3 4; do
    if out="$(az containerapp show -n "$1" -g "$RESOURCE_GROUP" -o none 2>&1)"; then return 0; fi
    if grep -qiE 'ResourceNotFound|could not be found|not found' <<<"$out"; then return 1; fi
    sleep $((i * 5))
  done
  die "Could not reach Azure to check app $1. Check your network and re-run."
}
require_registry() { az acr show -n "$ACR_NAME" -g "$RESOURCE_GROUP" -o none 2>/dev/null || die "Registry $ACR_NAME is missing. Run 02-create-registry.sh"; }
require_env() { az containerapp env show -n "$CONTAINERAPPS_ENV" -g "$RESOURCE_GROUP" -o none 2>/dev/null || die "Container Apps environment $CONTAINERAPPS_ENV is missing. Run 04-create-container-app-env.sh"; }

# Build an image in ACR (no local Docker needed) unless this tag is already there.
acr_build() {
  local image="$1" context="$2"
  if az acr repository show -n "$ACR_NAME" --image "$image:$IMAGE_TAG" -o none 2>/dev/null; then
    skip "image $image:$IMAGE_TAG"
  else
    log "Building $image:$IMAGE_TAG in $ACR_NAME"
    # The CLI streams the build log; if that connection drops the build still finishes in Azure.
    # So on failure, wait and check whether the image arrived before giving up.
    if ! az acr build -r "$ACR_NAME" -t "$image:$IMAGE_TAG" "$context"; then
      log "az acr build reported an error; checking whether the image was built anyway"
      local i
      for i in 1 2 3 4 5 6; do
        sleep 10
        if az acr repository show -n "$ACR_NAME" --image "$image:$IMAGE_TAG" -o none 2>/dev/null; then
          log "Image $image:$IMAGE_TAG is in the registry, continuing"
          return 0
        fi
      done
      die "Build of $image:$IMAGE_TAG failed. Check 'az acr task list-runs -r $ACR_NAME -o table' and re-run."
    fi
  fi
}
