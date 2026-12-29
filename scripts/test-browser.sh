#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/diffs-browser.XXXXXXXX")
trap 'rm -r "$scratch"' EXIT
xcrun swiftc -swift-version 5 -default-isolation MainActor -parse-as-library \
  App/Host/Browser/*.swift App/MacShared/Browser/*.swift App/macOS/Utils/NSWindow++.swift \
  App/Host/Tools/{BrowserTools,ToolServer}.swift App/MacShared/Simulator/AgentRecordings.swift \
  scripts/fixtures/browser.swift -o "$scratch/check"
TMPDIR="$scratch/" "$scratch/check"
