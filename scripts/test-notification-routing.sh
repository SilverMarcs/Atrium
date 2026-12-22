#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
scratch="${DIFFS_TEST_SCRATCH:-${TMPDIR:-/tmp}/diffs-notification-routing}"
mkdir -p "$scratch"
trap 'rm -f "$scratch/notification-routing-tests"' EXIT
xcrun swiftc -swift-version 6 -parse-as-library \
  App/Shared/Protocol/Models/PermissionMode.swift \
  App/Shared/Protocol/Protocol/{ClientActivity,ClientDevice,PushRegistration}.swift \
  App/macOS/Host/Tools/AgentAccess.swift App/macOS/Host/Server/Relay/PairedDevice.swift \
  App/macOS/Host/Server/Notifications/{MacAlerts,NotificationPresence,NotificationRouting}.swift \
  scripts/fixtures/notification-routing.swift -o "$scratch/notification-routing-tests"
"$scratch/notification-routing-tests"
