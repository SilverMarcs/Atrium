#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/diffs-simulators.XXXXXXXX")
trap 'rm -r "$scratch"' EXIT
xcrun swiftc -swift-version 5 -default-isolation MainActor -parse-as-library \
  App/macOS/Host/Simulator/*.swift App/macOS/Host/Integrations/Integration{Process,Error}.swift \
  App/macOS/Host/Tools/{SimulatorTools,AgentRecordings,ToolServer}.swift \
  scripts/fixtures/simulators.swift -o "$scratch/check"
"$scratch/check" "$scratch" "$@"
