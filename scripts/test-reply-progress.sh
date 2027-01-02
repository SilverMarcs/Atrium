#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="${DIFFS_TEST_SCRATCH:-${TMPDIR:-/tmp}/diffs-reply-progress}"
mkdir -p "$scratch"
trap 'rm -f "$scratch/reply-progress-tests"' EXIT
xcrun swiftc -swift-version 6 -parse-as-library \
  App/Protocol/Models/{TranscriptBlock,TranscriptMessage,TranscriptPage,ToolActivity,TranscriptRelay,TranscriptQuestionAnswer,AgentQuestion,AgentInteraction,AgentProvider,AgentThreadStatus,MediaSource,QueuedPrompt}.swift \
  App/Protocol/Wire/{AgentProviderInfo,LenientDecoding,WireTranscriptDelta}.swift \
  App/Shared/Client/Conversations/PendingPrompt.swift \
  App/Shared/Chat/{AssistantReply,ConversationTurns}.swift \
  App/Host/Integrations/Codex/{CodexTranscript,CodexLiveConversation,CodexAsyncQuestion,CodexQuestionReply}.swift \
  App/Host/Orchestration/RelayedMessage.swift \
  App/Host/Integrations/Forks/ForkHandoff.swift App/Host/Integrations/AgentProviderDefinition.swift \
  App/Host/Integrations/Contracts/AgentShellCommand.swift App/Host/Integrations/ToolActivity+{Provider,Shell}.swift \
  App/Host/Integrations/Media/ChatPages.swift App/Host/Integrations/Digest+Hex.swift \
  scripts/fixtures/reply-progress.swift \
  -o "$scratch/reply-progress-tests"
"$scratch/reply-progress-tests"
