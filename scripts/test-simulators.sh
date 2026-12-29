#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/diffs-simulators.XXXXXXXX")
trap 'rm -r "$scratch"' EXIT
xcrun swiftc -swift-version 5 -default-isolation MainActor -parse-as-library \
  App/Host/Simulator/*.swift App/MacShared/Simulator/*.swift App/Host/Process/{IntegrationProcess,IntegrationError}.swift \
  App/Host/Tools/{SimulatorTools,ToolServer,AgentRecordings}.swift \
  scripts/fixtures/simulators.swift -o "$scratch/check"
"$scratch/check" "$scratch" "$@"
