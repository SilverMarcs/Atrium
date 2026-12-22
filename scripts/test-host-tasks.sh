#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
scratch="${DIFFS_TEST_SCRATCH:-${TMPDIR:-/tmp}/diffs-host-tasks}"
mkdir -p "$scratch"
trap 'rm -f "$scratch/host-tasks-tests"' EXIT
xcrun swiftc -swift-version 6 -parse-as-library \
  App/Shared/Protocol/Models/{AgentInteraction,AgentQuestion,AgentModel,AgentProvider,AgentThreadStatus,GitChangeKind,GitModels,PermissionMode,PullRequest,QueuedPrompt,ScratchpadDraft,SnoozeDuration,TaskActions,TaskStartSettings}.swift \
  App/Shared/Protocol/Wire/{LenientDecoding,WireBackgroundSession,WireContextUsage,WireProvider,WireTask,WireTaskOrigin,WireTasksDelta,WireTasksSnapshot,WireTasksSnapshot+Delta,WireWorkspace}.swift \
  App/Shared/Client/Conversations/KeyedState.swift App/Shared/Client/Tasks/HostTasks.swift \
  scripts/fixtures/host-tasks.swift -o "$scratch/host-tasks-tests"
"$scratch/host-tasks-tests"
