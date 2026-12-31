#!/bin/bash
# Downloads the optional model into a disposable host directory.
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="$(mktemp -d "${DIFFS_TEST_SCRATCH:-${TMPDIR:-/tmp}}/diffs-dictation.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT
xcrun swiftc -swift-version 6 -parse-as-library -O -I Vendor/TinyASR -L Vendor/TinyASR \
  App/Host/Dictation/*.swift scripts/fixtures/dictation.swift -o "$scratch/check"
cd "$scratch"
say -v Samantha -o test.aiff 'Please review the changes in the settings screen and run the tests before sending the update.'
afconvert -f m4af -d aac@24000 -c 1 -b 64000 test.aiff test.m4a
./check
