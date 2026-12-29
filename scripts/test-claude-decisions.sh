#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
scratch="$(mktemp -d "${DIFFS_TEST_SCRATCH:-${TMPDIR:-/tmp}}/diffs-decisions.XXXXXXXX")"
trap 'rm -rf "$scratch"' EXIT
xcrun swiftc -swift-version 5 -enable-bare-slash-regex -default-isolation MainActor -parse-as-library \
  App/Protocol/Models/{AgentProvider,AgentThreadStatus,PermissionMode}.swift \
  App/Protocol/Wire/WireContextUsage.swift \
  App/Host/Integrations/Contracts/Agent{ContextUsage,Edits,ReadState,ShellCommand,Thread}.swift \
  App/MacShared/Process/IntegrationError.swift App/Host/Integrations/{Digest+Hex,UnixJSONConnection}.swift \
  App/Host/Integrations/Bridge/AgentBridge{Server,Connection}.swift \
  App/Host/Integrations/Claude/Claude{BackgroundSession,DecisionHook,DaemonClient}.swift \
  scripts/fixtures/claude-decisions.swift -o "$scratch/test"
"$scratch/test" "$scratch/Host's data"
