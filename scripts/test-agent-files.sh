#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
scratch="${DIFFS_TEST_SCRATCH:-${TMPDIR:-/tmp}/diffs-agent-files}"
mkdir -p "$scratch"
trap 'rm -rf "$scratch/agent-files-tests" "$scratch/home"' EXIT
xcrun swiftc -swift-version 6 -parse-as-library \
  App/Protocol/Models/AgentProvider.swift App/Protocol/Wire/{AgentProviderInfo,LenientDecoding}.swift App/Protocol/Protocol/HostTopic.swift \
  App/MacShared/HostLink/AgentFiles.swift App/Host/Local/AgentFilesStore.swift App/Host/Integrations/AgentProviderDefinition.swift \
  scripts/fixtures/agent-files.swift -o "$scratch/agent-files-tests"
"$scratch/agent-files-tests" "$scratch/home"
