#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="${ATRIUM_TEST_SCRATCH:-${TMPDIR:-/tmp}/atrium-prompt-rows}"
mkdir -p "$scratch"
trap 'rm -f "$scratch/prompt-rows-tests"' EXIT
xcrun swiftc -swift-version 6 -parse-as-library \
  App/Shared/Protocol/Models/{TranscriptBlock,TranscriptMessage,TranscriptPage,TranscriptToolCall,TranscriptRelay,TranscriptQuestionAnswer,AgentQuestion,AgentInteraction,AgentProvider,AgentThreadStatus,MediaSource,QueuedPrompt}.swift \
  App/Shared/Client/Conversations/{ConversationStore,KeyedState,PendingPrompt,PromptConfirmation,TranscriptMessage+Prompts}.swift \
  App/Shared/Utils/BackgroundHold.swift \
  scripts/fixtures/prompt-rows.swift \
  -o "$scratch/prompt-rows-tests"
"$scratch/prompt-rows-tests"
