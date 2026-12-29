#!/bin/bash
# Checks the background host's life with launchd, inside Diffs and on its own,
# in copies with an identity, data and launch agent of their own: installed
# ones aren't touched. Opens those copies' windows for a moment. Needs the team's signing certificate.
set -euo pipefail
cd "$(dirname "$0")/.."
id=com.SilverMarcs.Atrium.lifecycle
team=J52QUTREBS
scratch=$(mktemp -d "${TMPDIR:-/tmp}/diffs-background-host.XXXXXXXX")
products="$scratch/Build/Products/Debug"
app="$products/Diffs.app"
standalone="$scratch/Diffs Host.app"
service="gui/$(id -u)/$id.host"
data="$HOME/Library/Application Support/$id"

finish() {
  pkill -KILL -f "$app/Contents/MacOS/Diffs" || true
  kill -KILL "${second:-}" 2>/dev/null || true
  kill "${awake:-}" "${feed:-}" 2>/dev/null || true
  wait 2>/dev/null || true
  launchctl bootout "$service" 2>/dev/null || true
  # What it was writing.
  sleep 2
  pkill -KILL -f "${scratch##*/}" || true
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$app" "$standalone" 2>/dev/null || true
  defaults delete "$id" 2>/dev/null || true
  defaults delete "$id.host-updates" 2>/dev/null || true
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

# launchd starts it by a path inside its bundle, so this looks at the file that runs.
is_from() { local pid; pid=$(host); [ -n "$pid" ] && lsof -a -p "$pid" -d txt -Fn | grep -qF "/${1#"${scratch%/*}/"}/Contents/MacOS/"; }

slot=$(command -v xcslot || true)
for scheme in Diffs StandaloneHost; do
  $slot xcodebuild -scheme $scheme -configuration Debug -destination 'platform=macOS,arch=arm64' -derivedDataPath "$scratch" \
    PRODUCT_BUNDLE_IDENTIFIER=$id CODE_SIGN_ENTITLEMENTS= PROVISIONING_PROFILE_SPECIFIER= build > "$scratch/build.log" 2>&1 \
    || { grep -E 'error:' "$scratch/build.log"; fail "build"; }
done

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
codesign -dv "$app" 2>&1 | grep "TeamIdentifier=$team" >/dev/null || fail "The build isn't signed by the team"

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

# The host on its own, with an update of it to download. Sparkle's key is made up here.
open_standalone() { CLAUDE_CONFIG_DIR="$scratch/claude" CODEX_HOME="$scratch/codex" "$1/Contents/MacOS/DiffsHost" >/dev/null 2>&1 & second=$!; }
port=$((20000 + RANDOM % 20000))
public_key=$(swift -e 'import CryptoKit; import Foundation
let key = Curve25519.Signing.PrivateKey()
try key.rawRepresentation.base64EncodedString().write(toFile: CommandLine.arguments[1], atomically: true, encoding: .utf8)
print(key.publicKey.rawRepresentation.base64EncodedString())' "$scratch/sparkle-key")
standalone_copy() { # folder, build
  local info="$1/Diffs Host.app/Contents/Info.plist"
  mkdir -p "$1"; cp -R "$products/Diffs Host.app" "$1/"
  plutil -replace SUPublicEDKey -string "$public_key" "$info"
  plutil -replace SUFeedURL -string "http://127.0.0.1:$port/feed.xml" "$info"
  plutil -replace NSAppTransportSecurity -json '{"NSAllowsArbitraryLoads":true}' "$info"
  plutil -replace CFBundleVersion -string "$2" "$info"
  codesign -f -s "$certificate" --preserve-metadata=identifier,entitlements,flags "$1/Diffs Host.app" 2>/dev/null
}
standalone_copy "$scratch" 1; standalone_copy "$scratch/update" 999999
mkdir "$scratch/feed"
(cd "$scratch/feed" && exec python3 -m http.server "$port" --bind 127.0.0.1) >/dev/null 2>&1 & feed=$!

pid=$(host); open_standalone "$standalone"; sleep 4
[ "$(host)" = "$pid" ] || fail "a host on its own leaves Diffs' alone"
kill -KILL $second; wait $second 2>/dev/null || true
passed "a host on its own leaves Diffs' alone"

kill -KILL $gui; wait $gui 2>/dev/null || true
mv "$app" "$scratch/removed.app"
open_standalone "$standalone"
await "a host on its own takes over once Diffs is gone" is_from "$standalone"; await "it answers" client hello
[ "$(client hello)" = "$identity" ] || fail "it keeps the identity"
wait $second || fail "the one opened ends"
passed "a host on its own takes over once Diffs is gone, with its identity"

ditto -c -k --keepParent "$scratch/update/Diffs Host.app" "$scratch/feed/update.zip"
signature=$(swift -e 'import CryptoKit; import Foundation
let key = try Curve25519.Signing.PrivateKey(rawRepresentation: Data(base64Encoded: String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8))!)
print(try key.signature(for: Data(contentsOf: URL(filePath: CommandLine.arguments[2]))).base64EncodedString())' "$scratch/sparkle-key" "$scratch/feed/update.zip")
cat > "$scratch/feed/feed.xml" <<XML
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel><item>
<sparkle:version>999999</sparkle:version><enclosure url="http://127.0.0.1:$port/update.zip" type="application/octet-stream"
  length="$(stat -f %z "$scratch/feed/update.zip")" sparkle:edSignature="$signature" />
</item></channel></rss>
XML
is_updated() { [ "$(plutil -extract CFBundleVersion raw "$standalone/Contents/Info.plist")" = 999999 ]; }
# It looked for one as it started, and does again once that was long ago.
defaults delete "$id.host-updates" SULastCheckTime 2>/dev/null || true
client restart; await "a host on its own downloads its update" is_updated
sleep 12; await "it runs after its update" is_from "$standalone"; await "it answers after its update" client hello
passed "a host on its own updates itself"

mv "$scratch/removed.app" "$app"; open_app
await "a Diffs installed later takes over" is_from "$app/Contents/Helpers/DiffsHost.app"; await "it answers" client hello
[ "$(client hello)" = "$identity" ] || fail "it keeps the identity"
passed "a Diffs installed later takes over, with its identity"
echo "Background host checks passed"
