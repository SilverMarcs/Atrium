#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="${ATRIUM_TEST_SCRATCH:-${TMPDIR:-/tmp}/atrium-message-phases}"
mkdir -p "$scratch"
trap 'rm -f "$scratch/message-phase-tests"' EXIT
xcrun swiftc -swift-version 6 -parse-as-library \
  App/Shared/Protocol/Models/{TranscriptBlock,TranscriptMessage,TranscriptPage,TranscriptToolCall,TranscriptRelay,TranscriptQuestionAnswer,AgentQuestion,AgentInteraction,AgentProvider,AgentThreadStatus,MediaSource}.swift \
  App/Shared/Protocol/Wire/WireTranscriptDelta.swift \
  App/Shared/Client/Conversations/PendingPrompt.swift \
  App/Shared/Chat/{AssistantReply,ConversationTurns}.swift \
  App/macOS/Host/Integrations/Codex/{CodexTranscript,CodexLiveConversation,CodexAsyncQuestion,CodexQuestionReply}.swift \
  App/macOS/Host/Integrations/TranscriptToolCalls.swift \
  App/macOS/Host/Integrations/Media/ChatPages.swift \
  scripts/fixtures/codex-message-phases.swift \
  -o "$scratch/message-phase-tests"
"$scratch/message-phase-tests"
