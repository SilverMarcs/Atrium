#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="$(mktemp -d "${DIFFS_TEST_SCRATCH:-${TMPDIR:-/tmp}}/diffs-reply-streams.XXXXXXXX")"
trap 'rm -rf "$scratch"' EXIT
xcrun swiftc -swift-version 6 -parse-as-library App/Shared/Chat/LiveReplyMarkdown.swift \
    scripts/fixtures/reply-streams/{Replay,Tests}.swift -o "$scratch/tests"
"$scratch/tests"

# Optional Mac replay. Pass the Debug directory exported by xcslot --products-to.
if [[ ${1:-} == --preview ]]; then
    products="${2:?Pass the exported Debug products directory}"
    cp -R "$products/Highlightr_Highlightr.bundle" "$scratch/"
    xcrun swiftc -swift-version 5 -default-isolation MainActor -parse-as-library -I "$products" \
        "$products"/{SwiftMarkdownView,Highlightr}.o App/Shared/Chat/{LiveReplyMarkdown,ReplyAppendFade}.swift \
        scripts/fixtures/reply-streams/{Replay,Preview}.swift -o "$scratch/preview"
    "$scratch/preview" codex
    "$scratch/preview" claude
fi
