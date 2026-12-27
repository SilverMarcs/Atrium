#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="${DIFFS_TEST_SCRATCH:-${TMPDIR:-/tmp}/diffs-transcript-pages}"
mkdir -p "$scratch"
trap 'rm -f "$scratch/transcript-pages"' EXIT
xcrun swiftc -swift-version 6 -parse-as-library -whole-module-optimization \
  App/Shared/Protocol/{Models,Protocol,Wire}/*.swift \
  App/macOS/Host/Server/{ServerConnection,TranscriptStream}.swift \
  App/Shared/Client/Conversations/TranscriptPages.swift \
  App/Shared/Chat/{ConversationScrollPolicy,TranscriptTracker}.swift \
  scripts/fixtures/transcript-pages.swift -o "$scratch/transcript-pages"
"$scratch/transcript-pages"
