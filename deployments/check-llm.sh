#!/usr/bin/env bash
# Temporary diagnostic for "assistant could not be reached" / "area could not be analysed".
# 1) shows the backend's own log lines about the model call, 2) makes the same call from this machine.
# Never prints the API key.
[ -n "${BASH_VERSION:-}" ] || exec bash "$0" "$@"
source "$(dirname "${BASH_SOURCE[0]}")/config.sh"

# ---- 1. What the backend logged ----------------------------------------------------------------
if az account show -o none 2>/dev/null && containerapp_exists "$BACKEND_APP"; then
  log "Backend log lines about the model (latest 300 lines, filtered)"
  az containerapp logs show -n "$BACKEND_APP" -g "$RESOURCE_GROUP" --tail 300 2>/dev/null | tr -d '\r' \
    | grep -iE "claimsy|llm|openai|model|deployment|404|401|403|429|timeout|connect|error|warn" | tail -n 25 \
    || echo "    (nothing matching)"
fi

# ---- 2. The same call, from here ---------------------------------------------------------------
base="${OPENAI_BASE_URL:-$(dotenv_get OPENAI_BASE_URL "$BACKEND_DIR/.env")}"
key="${OPENAI_API_KEY:-$(dotenv_get OPENAI_API_KEY "$BACKEND_DIR/.env")}"
model="${OPENAI_MODEL:-$(dotenv_get OPENAI_MODEL "$BACKEND_DIR/.env")}"
[[ -n "$base" && -n "$key" && -n "$model" ]] || die "OPENAI_BASE_URL, OPENAI_API_KEY and OPENAI_MODEL must all be set (deploy.env or backend/.env)."
base="${base%/}"

log "Direct call: POST $base/responses  model=$model"
body_file="$(mktemp)"; trap 'rm -f "$body_file"' EXIT
code="$(printf 'header = "Authorization: Bearer %s"\n' "$key" | curl -sS -o "$body_file" -w '%{http_code}' \
  --config - -X POST "$base/responses" -H 'Content-Type: application/json' \
  --max-time 60 -d "{\"model\":\"$model\",\"input\":\"Reply with the single word: ok\",\"max_output_tokens\":50}" || echo "000")"
echo "    HTTP $code"
head -c 700 "$body_file" | tr -d '\r'; echo

case "$code" in
  200) echo "    OK: the endpoint, key and model work from here. If the app still fails, the problem is the container's network or settings; see the log lines above." ;;
  401|403) echo "    The key was rejected: wrong key, key from another resource, or no access to this deployment." ;;
  404) echo "    Not found: OPENAI_MODEL must be the DEPLOYMENT name in Foundry (not the model family), and the base URL must end in /openai/v1." ;;
  429) echo "    Rate limited or out of quota on the deployment." ;;
  000) echo "    No connection: check the base URL host name and your network." ;;
  *)   echo "    Unexpected response; read the message above." ;;
esac
