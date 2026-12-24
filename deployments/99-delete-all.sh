#!/usr/bin/env bash
# Also works when started with "sh script.sh": re-run under bash.
[ -n "${BASH_VERSION:-}" ] || exec bash "$0" "$@"
# Deletes the whole resource group (registry, environment, both apps, logs, and the apps' data). Asks first.
source "$(dirname "${BASH_SOURCE[0]}")/config.sh"
require_login

if ! resource_group_exists; then
  skip "nothing to delete: $RESOURCE_GROUP does not exist"
  exit 0
fi

read -r -p "Delete resource group '$RESOURCE_GROUP' and everything in it? Type its name to confirm: " answer
[[ "$answer" == "$RESOURCE_GROUP" ]] || die "Not confirmed."
az group delete -n "$RESOURCE_GROUP" --yes --no-wait
log "Deletion started."
