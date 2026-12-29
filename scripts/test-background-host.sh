#!/bin/bash
# Checks the background host's life with launchd, in a copy of Diffs with an
# identity, data and launch agent of its own: installed copies aren't touched.
# Opens that copy's window for a moment. Needs the team's signing certificate.
set -euo pipefail
cd "$(dirname "$0")/.."
id=com.SilverMarcs.Atrium.lifecycle
team=J52QUTREBS
scratch=$(mktemp -d "${TMPDIR:-/tmp}/diffs-background-host.XXXXXXXX")
app="$scratch/Build/Products/Debug/Diffs.app"
service="gui/$(id -u)/$id.host"
data="$HOME/Library/Application Support/$id"

finish() {
  pkill -KILL -f "$app/Contents/MacOS/Diffs" || true
  kill -KILL "${second:-}" 2>/dev/null || true
  kill "${awake:-}" 2>/dev/null || true
  wait 2>/dev/null || true
  launchctl bootout "$service" 2>/dev/null || true
  # What it was writing.
  sleep 2
  pkill -KILL -f "${scratch##*/}" || true
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$app" 2>/dev/null || true
  defaults delete "$id" 2>/dev/null || true
  rm -rf "$scratch" "$data" 2>/dev/null || { sleep 3; rm -rf "$scratch" "$data"; }
  rm -rf "$HOME/Library/Caches/$id" "$HOME/Library/WebKit/$id" "$HOME/Library/HTTPStorages/$id"
}
trap finish EXIT

host() { launchctl print "$service" 2>/dev/null | awk '/^\tpid =/ { print $3 }'; }
client() { "$scratch/client" "$@"; }
fail() { echo "FAILED: $1"; exit 1; }
passed() { echo "ok: $1"; }
# Waits up to 20 seconds for a command to succeed.
await() { local what=$1; shift; for _ in $(seq 100); do "$@" >/dev/null 2>&1 && return; sleep 0.2; done; fail "$what"; }
open_app() {
  mkdir -p "$scratch/claude" "$scratch/codex"
  CLAUDE_CONFIG_DIR="$scratch/claude" CODEX_HOME="$scratch/codex" "$app/Contents/MacOS/Diffs" >/dev/null 2>&1 &
  gui=$!
}
is_new() { local now; now=$(host); [ -n "$now" ] && [ "$now" != "$1" ]; }
is_gone() { [ -z "$(host)" ]; }

slot=$(command -v xcslot || true)
$slot xcodebuild -scheme Diffs -configuration Debug -destination 'platform=macOS,arch=arm64' -derivedDataPath "$scratch" \
  PRODUCT_BUNDLE_IDENTIFIER=$id CODE_SIGN_ENTITLEMENTS= PROVISIONING_PROFILE_SPECIFIER= build > "$scratch/build.log" 2>&1 \
  || { grep -E 'error:' "$scratch/build.log"; fail "build"; }

# The client passes for the app, which the host only answers.
printf '<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>%s</string></dict></plist>' $id > "$scratch/client.plist"
xcrun swiftc -swift-version 5 -default-isolation MainActor -enable-bare-slash-regex -parse-as-library -suppress-warnings -D DEBUG \
  $(find App/Protocol App/MacShared/HostLink App/MacShared/Browser -name '*.swift') App/MacShared/Simulator/SimulatorLink.swift \
  App/Shared/Client/Connection/{RemoteHostConnection,HostConnection,RelayClientChannel}.swift \
  App/Shared/Client/{HostClientError,Credentials/PairedHost}.swift scripts/fixtures/background-host.swift \
  -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker "$scratch/client.plist" -o "$scratch/client"
cp "$scratch/client" "$scratch/stranger"
certificate=$(codesign -dvv "$app" 2>&1 | sed -n 's/^Authority=\(Apple Development.*\)/\1/p' | head -1)
codesign -f -s "$certificate" -i $id "$scratch/client" 2>/dev/null
codesign -f -s - -i $id "$scratch/stranger" 2>/dev/null
codesign -dv "$app" 2>&1 | grep -q "TeamIdentifier=$team" || fail "The build isn't signed by the team"

open_app
await "opening Diffs starts the host" client hello
pid=$(host); identity=$(client hello)
passed "opening Diffs starts the host"

if "$scratch/stranger" hello >/dev/null 2>&1; then fail "answered a copy signed by someone else"; fi
passed "refuses a copy signed by someone else"

kill -KILL $gui; wait $gui 2>/dev/null || true; sleep 1
[ "$(host)" = "$pid" ] && client hello >/dev/null || fail "the host outlives a crash of the app"
open_app; sleep 5
[ "$(host)" = "$pid" ] || fail "opening Diffs again leaves the host alone"
kill -TERM $gui; wait $gui 2>/dev/null || true; sleep 1
[ "$(host)" = "$pid" ] || fail "the host outlives the app quitting"
passed "the host outlives the app"

project=$(client request project "$scratch"); sleep 1
kill -KILL "$pid"
await "launchd brings the host back after a crash" is_new "$pid"
[ "$(client hello)" = "$identity" ] || fail "keeps its identity"
client request tasks | grep -q "1 projects" || fail "keeps its projects"
passed "launchd brings the host back after a crash, with its identity and projects"

pid=$(host); kill -TERM "$pid"
await "launchd brings the host back after a termination" is_new "$pid"
# Up and holding its lock, before another host tries for it.
await "the host answers after a termination" client hello
passed "launchd brings the host back after a termination"

pid=$(host); XPC_SERVICE_NAME=$id.host "$app/Contents/Helpers/DiffsHost.app/Contents/MacOS/DiffsHost" >/dev/null 2>&1 & second=$!
sleep 3; [ "$(host)" = "$pid" ] && client hello >/dev/null || fail "a second host leaves the first alone"
kill -KILL $second; wait $second 2>/dev/null || true
passed "a second host leaves the first alone"

# macOS takes no pictures of windows while the display sleeps.
caffeinate -u -t 120 & awake=$!
client page "$scratch" || fail "what a user does to a page reaches it"
passed "a page takes clicks, text, drops, swipes and popups, and its picture pauses out of sight"

client restart; await "restarts when asked" is_new "$pid"; client hello >/dev/null
passed "restarts when asked"

# The same program as another file, as an update leaves it.
binary="$app/Contents/Helpers/DiffsHost.app/Contents/MacOS/DiffsHost"
pid=$(host); client request run "$project" "$scratch" "sleep 25" >/dev/null
cp "$binary" "$scratch/updated"; mv "$scratch/updated" "$binary"
sleep 18; [ "$(host)" = "$pid" ] || fail "an update waits for a running command"
await "moves to an update once the command ends" is_new "$pid"; await "the host answers after an update" client hello
passed "an update waits for a running command, then the host moves to it by itself"

client stop; await "stops everything" is_gone
launchctl kickstart "$service"; sleep 3
is_gone || fail "stays stopped at login"
passed "stops everything, and stays stopped at login"

open_app; await "opening Diffs undoes the stop" client hello
passed "opening Diffs undoes the stop"
echo "Background host checks passed"
