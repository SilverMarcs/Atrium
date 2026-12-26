#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="${DIFFS_TEST_SCRATCH:-${TMPDIR:-/tmp}/diffs-reply-progress}"
mkdir -p "$scratch"
trap 'rm -f "$scratch/reply-progress-tests"' EXIT
xcrun swiftc -swift-version 6 -parse-as-library \
  App/Shared/Protocol/Models/{TranscriptBlock,TranscriptMessage,TranscriptPage,TranscriptToolCall,TranscriptRelay,TranscriptQuestionAnswer,AgentQuestion,AgentInteraction,AgentProvider,AgentThreadStatus,MediaSource}.swift \
  App/Shared/Protocol/Wire/{LenientDecoding,WireBackgroundSession,WireTranscriptDelta}.swift \
  App/Shared/Client/Conversations/PendingPrompt.swift \
  App/Shared/Subagents/Subagents.swift \
  App/Shared/Chat/{AssistantReply,ConversationTurns,TranscriptBlock+Presentation}.swift \
  App/macOS/Host/Integrations/Codex/{CodexTranscript,CodexLiveConversation,CodexAsyncQuestion,CodexQuestionReply}.swift \
  App/macOS/Host/Orchestration/RelayedMessage.swift \
  App/macOS/Host/Integrations/Forks/ForkHandoff.swift \
  App/macOS/Host/Integrations/TranscriptToolCalls.swift \
  App/macOS/Host/Integrations/Media/ChatPages.swift App/macOS/Host/Integrations/Digest+Hex.swift \
  scripts/fixtures/reply-progress.swift \
  -o "$scratch/reply-progress-tests"
"$scratch/reply-progress-tests"
