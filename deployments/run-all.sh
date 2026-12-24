#!/usr/bin/env bash
# Also works when started with "sh script.sh": re-run under bash.
[ -n "${BASH_VERSION:-}" ] || exec bash "$0" "$@"
# Run steps 1-6 in order. Every step skips what already exists, so this is safe to repeat.
cd "$(dirname "${BASH_SOURCE[0]}")"
set -euo pipefail

for step in 01-create-resource-group 02-create-registry 03-create-log-analytics \
            04-create-container-app-env 05-deploy-backend 06-deploy-frontend; do
  printf '\n######## %s ########\n' "$step"
  bash "./$step.sh"
done
