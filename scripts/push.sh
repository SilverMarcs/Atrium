#!/bin/bash
# Push main for Sparkle. Only request App Review when explicitly asked.
set -euo pipefail
if [[ $# -gt 1 || ( $# -eq 1 && $1 != --ios ) ]]; then
  echo "Usage: ./scripts/push.sh [--ios]" >&2
  exit 2
fi
[[ "$(git branch --show-current)" == main ]] || { echo "Run from main." >&2; exit 1; }
sha=$(git rev-parse HEAD)
git push origin main
if [[ ${1:-} == --ios ]]; then
  gh workflow run ios-release.yml --repo SilverMarcs/Atrium --ref main -f "sha=$sha"
fi
