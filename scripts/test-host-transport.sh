#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="${DIFFS_TEST_SCRATCH:-${TMPDIR:-/tmp}/diffs-transport}"
mkdir -p "$scratch"
trap 'rm -f "$scratch/transport-tests"' EXIT
xcrun swiftc -swift-version 6 -parse-as-library -whole-module-optimization \
  App/Shared/Protocol/{Models,Protocol,Wire,Secure,Transport}/*.swift \
  App/Shared/Client/{Connection/{RemoteHostConnection,HostConnection,RelayClientChannel},HostClientError,Credentials/PairedHost}.swift \
  scripts/fixtures/host-transport.swift -o "$scratch/transport-tests"
"$scratch/transport-tests"
