#!/bin/bash
# Push main for Sparkle. Only request App Review when explicitly asked.
set -euo pipefail
if [[ $# -gt 1 || ( $# -eq 1 && $1 != --app-store ) ]]; then
  echo "Usage: ./scripts/push.sh [--app-store]" >&2
  exit 2
fi
[[ "$(git branch --show-current)" == main ]] || { echo "Run from main." >&2; exit 1; }
sha=$(git rev-parse HEAD)
git push origin main
if [[ ${1:-} == --app-store ]]; then
  gh workflow run app-store.yml --repo SilverMarcs/Diffs --ref main -f "sha=$sha"
fi
