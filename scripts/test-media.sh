#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="${DIFFS_TEST_SCRATCH:-${TMPDIR:-/tmp}/diffs-media}"
mkdir -p "$scratch"
trap 'rm -f "$scratch/media-tests"' EXIT
xcrun swiftc -swift-version 6 -parse-as-library -whole-module-optimization \
  App/Protocol/{Models,Protocol,Wire}/*.swift \
  App/Shared/Chat/Media/{MediaBuffer,HostMediaLoader,MediaFile}.swift App/Protocol/Media/AVURLAsset+PosterFrame.swift \
  App/Host/Integrations/Media/TranscriptImage.swift \
  scripts/fixtures/{media,media-transfers}.swift -o "$scratch/media-tests"
"$scratch/media-tests"
