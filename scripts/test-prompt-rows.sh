#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="${DIFFS_TEST_SCRATCH:-${TMPDIR:-/tmp}/diffs-prompt-rows}"
mkdir -p "$scratch"
trap 'rm -f "$scratch/prompt-rows-tests"' EXIT
xcrun swiftc -swift-version 6 -parse-as-library \
  App/Protocol/Models/{TranscriptBlock,TranscriptMessage,TranscriptPage,ToolActivity,TranscriptRelay,TranscriptQuestionAnswer,AgentQuestion,AgentInteraction,AgentProvider,AgentThreadStatus,MediaSource,QueuedPrompt}.swift \
  App/Shared/Client/Conversations/{ConversationStore,KeyedState,PendingPrompt,TranscriptMessage+Prompts}.swift \
  App/Shared/Chat/Timeline/{HistoryRowPlacement,TimelinePin}.swift \
  App/Shared/Chat/Timeline/TimelineAnchorSpace.swift App/macOS/Chat/SessionChatTurnSpace.swift \
  App/Shared/Utils/BackgroundHold.swift \
  scripts/fixtures/prompt-rows.swift \
  -o "$scratch/prompt-rows-tests"
"$scratch/prompt-rows-tests"
