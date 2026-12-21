#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/diffs-browser.XXXXXXXX")
trap 'rm -r "$scratch"' EXIT
xcrun swiftc -swift-version 5 -default-isolation MainActor -parse-as-library \
  App/macOS/Host/Browser/*.swift App/macOS/Utils/NSWindow++.swift \
  App/macOS/Host/Tools/{BrowserTools,AgentRecordings,ToolServer}.swift \
  scripts/fixtures/browser.swift -o "$scratch/check"
TMPDIR="$scratch/" "$scratch/check"
