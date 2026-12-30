#!/bin/bash
# Push main for Sparkle. Only request App Review when explicitly asked: that
# first gives every app the same new version, the next patch unless named.
set -euo pipefail
usage() { echo "Usage: ./scripts/push.sh [--app-store [X.Y.Z]]" >&2; exit 2; }
[[ $# -eq 0 || ( $# -le 2 && $1 == --app-store ) ]] || usage
[[ "$(git branch --show-current)" == main ]] || { echo "Run from main." >&2; exit 1; }
if [[ ${1:-} == --app-store ]]; then
  project=Diffs.xcodeproj/project.pbxproj
  git diff --quiet HEAD -- "$project" || { echo "Commit $project first." >&2; exit 1; }
  current=$(awk -F'[ ;]+' '/MARKETING_VERSION = /{print $3; exit}' "$project")
  version=${2:-${current%.*}.$((${current##*.} + 1))}
  [[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || usage
  if [[ $version != "$current" ]]; then
    sed -i '' "s/MARKETING_VERSION = .*;/MARKETING_VERSION = $version;/" "$project"
    git commit -m "Set version $version" -- "$project"
  fi
fi
sha=$(git rev-parse HEAD)
git push origin main
if [[ ${1:-} == --app-store ]]; then
  gh workflow run app-store.yml --repo SilverMarcs/Diffs --ref main -f "sha=$sha"
fi
