#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="${DIFFS_TEST_SCRATCH:-${TMPDIR:-/tmp}/diffs-reply-progress}"
mkdir -p "$scratch"
trap 'rm -f "$scratch/reply-progress-tests"' EXIT
xcrun swiftc -swift-version 6 -parse-as-library \
  App/Protocol/Models/{TranscriptBlock,TranscriptMessage,TranscriptPage,TranscriptToolCall,TranscriptRelay,TranscriptQuestionAnswer,AgentQuestion,AgentInteraction,AgentProvider,AgentThreadStatus,MediaSource}.swift \
  App/Protocol/Wire/{LenientDecoding,WireBackgroundSession,WireTranscriptDelta}.swift \
  App/Shared/Client/Conversations/PendingPrompt.swift \
  App/Shared/Subagents/Subagents.swift \
  App/Shared/Chat/{AssistantReply,ConversationTurns,TranscriptBlock+Presentation}.swift \
  App/Host/Integrations/Codex/{CodexTranscript,CodexLiveConversation,CodexAsyncQuestion,CodexQuestionReply}.swift \
  App/Host/Orchestration/RelayedMessage.swift \
  App/Host/Integrations/Forks/ForkHandoff.swift \
  App/Host/Integrations/TranscriptToolCalls.swift \
  App/Host/Integrations/Media/ChatPages.swift App/Host/Integrations/Digest+Hex.swift \
  scripts/fixtures/reply-progress.swift \
  -o "$scratch/reply-progress-tests"
"$scratch/reply-progress-tests"
