#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
scratch="${DIFFS_TEST_SCRATCH:-${TMPDIR:-/tmp}/diffs-host-tasks}"
mkdir -p "$scratch"
trap 'rm -f "$scratch/host-tasks-tests"' EXIT
xcrun swiftc -swift-version 6 -parse-as-library \
  App/Host/Integrations/{AgentLoad,AgentProviderDefinition}.swift App/MacShared/HostLink/AgentAccess.swift \
  App/Protocol/Models/{AgentInteraction,AgentQuestion,AgentModel,AgentProvider,AgentThreadStatus,GitChangeKind,GitModels,PermissionMode,PullRequest,QueuedPrompt,ScratchpadDraft,SnoozeDuration,TaskActions,TaskStartCheckout,TaskStartSettings}.swift \
  App/Protocol/Wire/{AgentProviderInfo,LenientDecoding,WireBackgroundSession,WireContextUsage,WireProvider,WireTask,WireTaskOrigin,WireTasksDelta,WireTasksSnapshot,WireTasksSnapshot+Delta,WireWorkspace}.swift \
  App/Shared/Client/Conversations/KeyedState.swift App/Shared/Client/Credentials/UserDefaults+AppGroup.swift App/Shared/Client/Tasks/{HostTasks,TaskDraft,WorkspaceRef}.swift \
  App/Shared/Tasks/TaskPermissionSelection.swift App/Shared/Hosts/NewChatDefaults.swift scripts/fixtures/{host-tasks,new-chat-defaults}.swift -o "$scratch/host-tasks-tests"
"$scratch/host-tasks-tests"
