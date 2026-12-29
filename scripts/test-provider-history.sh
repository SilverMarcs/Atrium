#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="$(mktemp -d "${DIFFS_TEST_SCRATCH:-${TMPDIR:-/tmp}}/diffs-history-tests.XXXXXXXX")"
trap 'rm -rf "$scratch"' EXIT
xcrun swiftc -swift-version 5 -enable-bare-slash-regex -default-isolation MainActor -parse-as-library -whole-module-optimization \
  App/Shared/Protocol/{Models,Protocol,Wire}/*.swift \
  App/macOS/Host/Integrations/Contracts/{AgentThread,AgentShellCommand,AgentContextUsage,AgentEdits,AgentReadState,AgentBackgroundSession,HistoryPage}.swift \
  App/macOS/Host/Integrations/{IntegrationError,TranscriptToolCalls,Digest+Hex,JSONLines}.swift \
  App/macOS/Host/Integrations/Media/{ChatPages,PageImageScope,PromptAttachments,TranscriptMedia,TranscriptImage}.swift App/Shared/Chat/Media/AVURLAsset+PosterFrame.swift \
  App/macOS/Host/Integrations/Claude/Claude{SessionHistory,SessionMetadata,Transcript,Permissions}.swift \
  App/macOS/Host/Integrations/Codex/Codex{Transcript,LiveConversation,AsyncQuestion,QuestionReply,HistoryReader,SavedItems,Socket}.swift \
  App/macOS/Host/Integrations/Antigravity/AntigravityConversation.swift \
  App/macOS/Host/Tasks/PromptQueue.swift \
  App/macOS/Host/Server/Feeds/{TopicFeed,TranscriptFeed}.swift \
  App/macOS/Host/Orchestration/RelayedMessage.swift \
  scripts/fixtures/provider-history.swift -o "$scratch/tests"
TMPDIR="$scratch" python3 scripts/fixtures/history-server.py "$scratch/tests"
