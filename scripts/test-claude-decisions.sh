#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
scratch="$(mktemp -d "${DIFFS_TEST_SCRATCH:-${TMPDIR:-/tmp}}/diffs-decisions.XXXXXXXX")"
trap 'rm -rf "$scratch"' EXIT
xcrun swiftc -swift-version 5 -enable-bare-slash-regex -default-isolation MainActor -parse-as-library \
  App/Shared/Protocol/Models/{AgentProvider,AgentThreadStatus,PermissionMode}.swift \
  App/Shared/Protocol/Wire/WireContextUsage.swift \
  App/macOS/Host/Integrations/Contracts/Agent{ContextUsage,Edits,ReadState,ShellCommand,Thread}.swift \
  App/macOS/Host/Integrations/{IntegrationError,UnixJSONConnection,Digest+Hex}.swift \
  App/macOS/Host/Integrations/Bridge/AgentBridge{Server,Connection}.swift \
  App/macOS/Host/Integrations/Claude/Claude{BackgroundSession,DecisionHook,DaemonClient}.swift \
  scripts/fixtures/claude-decisions.swift -o "$scratch/test"
"$scratch/test" "$scratch/Host's data"
