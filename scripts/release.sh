#!/usr/bin/env bash
# Diffs release pipeline.
# Usage:
#   ./release.sh                  bump patch (1.2.0 -> 1.2.1)
#   ./release.sh --minor          bump minor (1.2.0 -> 1.3.0)
#   ./release.sh --major          bump major (1.2.0 -> 2.0.0)
#   ./release.sh <version>        explicit version (e.g. 2.5.0)
#   ./release.sh --check          verify setup without preparing a version
#   add --nightly                 release to the nightly channel only
#   add --nightly --branch <name> release a branch to the nightly channel
#   ./release.sh --promote <tag>  make a nightly release (e.g. v1.3.70) stable
#   add --force                   release or promote to stable even if the App Store
#                                 iPhone app is behind
#   ./release.sh --ci --force    publish the stable build from GitHub Actions
#
# Two channels share one app and one feed. Nightly releases carry
# <sparkle:channel>nightly</sparkle:channel>, so only Macs set to Nightly in
# Settings → Updates see them; stable releases have no channel and reach every
# Mac. Promoting rebuilds nothing: it drops the nightly channel from that
# release's feed entry and marks its GitHub release as latest. Stable releases
# and promotions check the iPhone app live on the App Store (with asc) and
# refuse while it speaks an older host protocol than the Mac release, so stable
# Macs always work with App Store iPhones.
#
# A branch's nightlies number their builds from the next thousand above main's,
# so main's stable releases don't replace them. The version bump goes to the
# branch and only the feed entry to main. Once the branch is merged, stable
# releases continue from its version and reach every Mac, nightly ones included.
#
# Releases whatever is on origin/main (or --branch), whatever this checkout's
# branch or uncommitted changes: it builds in its own worktree under
# .asc/release. A release carries the notarized macOS app, and its host on its
# own for Macs without the app, each with a feed. The build number always increments
# by 1; without --branch, the version bump and the feed are committed onto main.
# GitHub Actions uses its job token for that push to avoid another release run.
set -euo pipefail

# ----- Config -----
PROJECT="Diffs.xcodeproj"
PBXPROJ="$PROJECT/project.pbxproj"
# What a release carries: the app, and its host as an app of its own. The first is the main one.
SCHEMES=(Diffs StandaloneHost)
DMG_NAMES=(Diffs.dmg DiffsHost.dmg)
APPCASTS=(appcast.xml appcast-host.xml)
INFO_PLISTS=(App/macOS/Info.plist App/StandaloneHost/Info.plist)
TEAM_ID="J52QUTREBS"
REPO="SilverMarcs/Diffs"
GH_ACCOUNT="${GH_ACCOUNT:-SilverMarcs}"
NOTARY_PROFILE="${NOTARY_PROFILE:-swiftterminal-notary}"
SPARKLE_ACCOUNT="com.SilverMarcs.Atrium.sparkle"
# Optional private-key file for unattended signing without a Keychain prompt.
SPARKLE_KEY_FILE="${SPARKLE_KEY_FILE:-}"
EXPORT_PLIST="ExportOptions.plist"
APPCAST_BASE_URL="https://github.com/${REPO}/releases/download"
# What stable releases check: the App Store iPhone app.
IOS_BUNDLE_ID="com.SilverMarcs.Atrium"


REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# Temporary release checkout, removed after a successful release or --check.
# Failed releases retain it for inspection and recovery.
WORKTREE="$REPO_ROOT/.asc/release"
OUT_DIR="$REPO_ROOT/.asc/out"

log()   { printf "\033[1;34m==>\033[0m %s\n" "$*"; }
warn()  { printf "\033[1;33m==>\033[0m %s\n" "$*" >&2; }
fatal() { printf "\033[1;31m==>\033[0m %s\n" "$*" >&2; exit 1; }

remove_release_worktree() {
  log "Removing release worktree"
  cd "$REPO_ROOT"
  # The dedicated release checkout can contain generated build files.
  git worktree remove --force "$WORKTREE"
}

# ----- Locate sign_update (Sparkle EdDSA signer) -----
find_sign_update() {
  local candidate slot_dir
  if [[ "$CI_RELEASE" == false ]]; then
    while IFS= read -r slot_dir; do
      for candidate in \
        "$slot_dir"/DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin/sign_update \
        "$slot_dir"/DerivedData/SourcePackages/checkouts/Sparkle/bin/sign_update; do
        [[ -x "$candidate" ]] && { echo "$candidate"; return; }
      done
    done < <(xcslot slots list --from "$REPO_ROOT" --json | python3 -c '
import json, sys
for slot in json.load(sys.stdin)["data"]["slots"]:
    print(slot["path"])
')
  fi
  # Xcode itself may already have resolved Sparkle before the first slot build.
  for candidate in \
    "$HOME"/Library/Developer/Xcode/DerivedData/*/SourcePackages/artifacts/sparkle/Sparkle/bin/sign_update \
    "$HOME"/Library/Developer/Xcode/DerivedData/*/SourcePackages/checkouts/Sparkle/bin/sign_update; do
    [[ -x "$candidate" ]] && { echo "$candidate"; return; }
  done
}

sign_feeds() {
  local feed
  for feed in "${APPCASTS[@]}"; do
    "$SIGN_UPDATE" "${SPARKLE_SIGNING[@]}" "$feed" --disable-signing-warning
    "$SIGN_UPDATE" "${SPARKLE_SIGNING[@]}" --verify "$feed"
  done
}

# Pushes this checkout's HEAD to BRANCH, replaying it on top if the branch moved.
push_to_branch() {
  log "Pushing to $BRANCH"
  if ! git push --quiet origin "HEAD:refs/heads/$BRANCH"; then
    git fetch --quiet origin "$BRANCH"
    git rebase --quiet "origin/$BRANCH" || fatal "Couldn't rebase onto $BRANCH. Push it by hand from $WORKTREE."
    git push --quiet origin "HEAD:refs/heads/$BRANCH"
  fi
}

# Adds NEW_ITEMS to this checkout's feeds, with notes on what changed since the last stable release.
add_feed_items() {
  python3 - "$BASE" "${#APPCASTS[@]}" "${APPCASTS[@]}" "${NEW_ITEMS[@]}" <<'PY'
from html import escape
from pathlib import Path
from subprocess import check_output
import sys
from xml.etree import ElementTree

base, count = sys.argv[1], int(sys.argv[2])
feeds, new_items = sys.argv[3:3 + count], sys.argv[3 + count:]
sparkle = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
items = ElementTree.fromstring(Path(feeds[0]).read_text()).findall("channel/item")

# Both channels use the stable baseline so a promoted nightly has complete notes.
previous_version = next(
    (item.findtext(sparkle + "shortVersionString") for item in items
     if item.find(sparkle + "channel") is None),
    None,
)
description = ""
if previous_version:
    subjects = check_output(
        ["git", "log", "--no-merges", "--format=%s", "--extended-regexp", "--invert-grep",
         "--grep=^(Release (v[0-9]|iOS )|Promote v[0-9])",
         f"refs/tags/v{previous_version}..{base}", "--"],
        encoding="utf-8",
    ).splitlines()
    bullets = "\n".join(f"<li>{escape(subject)}</li>" for subject in subjects if subject)
    if bullets:
        description = f"            <description><![CDATA[<ul>\n{bullets}\n</ul>]]></description>\n"

for feed, new_item in zip(feeds, new_items):
    path = Path(feed)
    text = path.read_text()
    new_item = new_item.replace("            <enclosure", description + "            <enclosure", 1)
    i = text.find("<item>")
    if i < 0:
        i = text.find("</channel>")
        if i < 0:
            sys.exit(f"No channel found in {feed}")
    # back up to start of line containing the marker
    line_start = text.rfind("\n", 0, i) + 1
    path.write_text(text[:line_start] + new_item + "\n" + text[line_start:])
PY
  sign_feeds
}

# Adds a branch release to main's feeds and nothing else. The branch's commits
# stay off main, and [skip ci] keeps the push from starting a stable release.
publish_branch_feed() {
  local attempt feed
  for attempt in 1 2 3; do
    # The notes start at the newest stable tag, which may have landed since.
    git fetch --quiet origin main --tags
    git checkout --quiet --detach origin/main
    for feed in "${APPCASTS[@]}"; do
      # The branch may be what introduces it.
      [[ -e "$feed" ]] || git show "$BASE:$feed" > "$feed"
    done
    add_feed_items
    git add "${APPCASTS[@]}"
    git commit --quiet -m "Release $TAG to the nightly feed [skip ci]"
    if git push --quiet origin HEAD:main; then return; fi
    warn "main moved; adding $TAG to its newer feed"
  done
  fatal "Couldn't push the feed. $TAG is on GitHub, but Macs won't see it yet."
}

# The host protocol version in commit $1, wherever HostProtocol.swift lived then.
protocol_version_at() {
  git grep -h 'static let version' "$1" -- '*/HostProtocol.swift' | sed -nE 's/.*static let version = ([0-9]+).*/\1/p'
}

# Prints "<version> <build>" for the iPhone app live on the App Store.
live_ios_release() {
  local app_id
  app_id="$(asc apps list --bundle-id "$IOS_BUNDLE_ID" --output json | python3 -c 'import json,sys; print(json.load(sys.stdin)["data"][0]["id"])')" \
    || fatal "Couldn't find the App Store app for $IOS_BUNDLE_ID with asc."
  asc versions list --app "$app_id" --platform IOS --include build --paginate --output json | python3 -c '
import json, sys
response = json.load(sys.stdin)
builds = {b["id"]: b["attributes"]["version"] for b in response.get("included", []) if b["type"] == "builds"}
def live(version):
    attributes = version["attributes"]
    state = attributes.get("appVersionState")
    return state == "READY_FOR_DISTRIBUTION" if state else attributes.get("appStoreState") == "READY_FOR_SALE"
versions = sorted(filter(live, response["data"]), key=lambda v: v["attributes"]["createdDate"])
if not versions:
    sys.exit("No iPhone version is live on the App Store.")
newest = versions[-1]
build = (newest["relationships"].get("build", {}).get("data") or {}).get("id")
print(newest["attributes"]["versionString"], builds.get(build, ""))
'
}

# Stops a stable release of $1 (a commit or tag, named $2) while App Store
# iPhones speak an older host protocol than it, unless --force.
check_app_store_iphone() {
  local rev="$1" name="$2"
  if [[ "$FORCE" == true ]]; then
    warn "--force: not checking the App Store iPhone app"
    return
  fi
  log "Checking the iPhone app on the App Store"
  local ios ios_version ios_build ios_commit mac_protocol ios_protocol
  ios="$(live_ios_release)" || fatal "Couldn't read the live iPhone version."
  read -r ios_version ios_build <<<"$ios"
  [[ -n "$ios_build" ]] || fatal "The live iPhone version $ios_version has no build. Pass --force to release anyway."
  ios_commit="$(git log origin/main --format=%H -n1 -F --grep="Release iOS $ios_version ($ios_build)")"
  if [[ -z "$ios_commit" ]]; then
    ios_commit="$(git rev-parse --verify -q "refs/tags/ios/$ios_version-$ios_build^{commit}")" \
      || fatal "No source commit for iOS $ios_version ($ios_build). Pass --force to release anyway."
    git merge-base --is-ancestor "$ios_commit" origin/main || fatal "iOS source is not on main."
  fi
  mac_protocol="$(protocol_version_at "$rev")"
  ios_protocol="$(protocol_version_at "$ios_commit")"
  [[ -n "$mac_protocol" && -n "$ios_protocol" ]] || fatal "Couldn't read HostProtocol.version."
  (( mac_protocol <= ios_protocol )) \
    || fatal "$name speaks host protocol $mac_protocol, but App Store iPhones ($ios_version, build $ios_build) speak $ios_protocol. Release the iPhone app first, or pass --force."
  log "App Store iPhone app $ios_version ($ios_build) speaks protocol $ios_protocol; $name speaks $mac_protocol"
}

# Drops the nightly channel from release $1's feed entry and makes it the latest release.
promote() {
  local tag="$1" version="${1#v}"
  [[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || fatal "Bad tag: $tag (expected e.g. v1.3.70)"
  git rev-parse --verify --quiet "refs/tags/$tag" >/dev/null || fatal "No release tag $tag."
  # The release commit itself may have been replayed onto main, so look for what it was built from.
  git merge-base --is-ancestor "refs/tags/$tag^" origin/main \
    || fatal "$tag was built from a branch that isn't on main. Merge the branch instead."

  check_app_store_iphone "$tag" "$tag"

  log "Updating the feeds"
  python3 - "$version" "${APPCASTS[@]}" <<'PYPROMOTE'
import pathlib, re, sys
version, *feeds = sys.argv[1:]
for feed in feeds:
    path = pathlib.Path(feed)
    text = path.read_text()
    items = list(re.finditer(r"[ \t]*<item>.*?</item>", text, flags=re.S))
    item = next((m for m in items if f"<sparkle:shortVersionString>{version}</sparkle:shortVersionString>" in m[0]), None)
    if item is None:
        sys.exit(f"{version} isn't in {feed}.")
    if "<sparkle:channel>nightly</sparkle:channel>" not in item[0]:
        sys.exit(f"{version} is already stable.")
    promoted = re.sub(r"\n[ \t]*<sparkle:channel>nightly</sparkle:channel>", "", item[0])
    path.write_text(text[:item.start()] + promoted + text[item.end():])
PYPROMOTE
  sign_feeds

  log "Committing the promotion"
  git add "${APPCASTS[@]}"
  git commit --quiet -m "Promote ${tag} to stable"

  log "Marking GitHub release $tag as latest"
  gh release edit "$tag" --repo "$REPO" --prerelease=false --latest >/dev/null

  push_to_branch
  remove_release_worktree
  log "Done. $tag is stable: https://github.com/${REPO}/releases/tag/${tag}"
  log "Run git pull in $REPO_ROOT to pick up the promotion."
}

# ----- Arguments -----
NIGHTLY=false
FORCE=false
CI_RELEASE=false
PROMOTE_TAG=""
BRANCH="main"
ARGS=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --help|-h) awk 'NR > 1 { if (!/^#/) exit; print }' "$0"; exit 0 ;;
    --nightly) NIGHTLY=true ;;
    --force) FORCE=true ;;
    --ci) CI_RELEASE=true ;;
    --promote) [[ $# -ge 2 ]] || fatal "--promote needs a tag, e.g. --promote v1.3.70"
               PROMOTE_TAG="$2"; shift ;;
    --branch) [[ $# -ge 2 ]] || fatal "--branch needs a name, e.g. --nightly --branch background-host"
              BRANCH="$2"; shift ;;
    *) ARGS+=("$1") ;;
  esac
  shift
done
set -- ${ARGS[@]+"${ARGS[@]}"}
CHECK_ONLY=false
[[ "${1:-}" != "--check" ]] || CHECK_ONLY=true
[[ -z "$PROMOTE_TAG" || $# -eq 0 ]] || fatal "--promote takes no other version arguments."
[[ -z "$PROMOTE_TAG" || "$NIGHTLY" == false ]] || fatal "--promote and --nightly don't go together."
[[ "$BRANCH" == main || "$NIGHTLY" == true ]] || fatal "--branch only goes with --nightly."
if [[ "$CI_RELEASE" == true ]]; then
  [[ "${GITHUB_ACTIONS:-}" == true && "${GITHUB_REPOSITORY:-}" == "$REPO" &&
     "${GITHUB_REF:-}" == refs/heads/main && "$FORCE" == true && "$NIGHTLY" == false &&
     -z "$PROMOTE_TAG" && $# -eq 0 ]] || fatal "--ci --force is only for the stable main workflow."
  [[ -r "$SPARKLE_KEY_FILE" && -n "${DIFFS_CI_PROFILE:-}" && -r "${DIFFS_CI_EXPORT_OPTIONS:-}" ]] \
    || fatal "Missing CI signing credentials."
fi

# ----- Pre-flight guards -----
log "Pre-flight checks"
cd "$REPO_ROOT"

[[ "$NIGHTLY" == true || "$FORCE" == true ]] || command -v asc >/dev/null 2>&1 \
  || fatal "asc not found; a stable release checks the App Store iPhone app with it. Pass --nightly or --force."

# Promoting rebuilds nothing, so it needs no signing or notarizing.
if [[ -z "$PROMOTE_TAG" ]]; then
  security find-identity -v -p codesigning | grep -q "Developer ID Application: .*($TEAM_ID)" \
    || fatal "Developer ID Application cert not found in keychain. Create one via Xcode → Settings → Accounts → Manage Certificates."

  xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1 \
    || fatal "Notary keychain profile '$NOTARY_PROFILE' missing. Create with: xcrun notarytool store-credentials $NOTARY_PROFILE --apple-id <id> --team-id $TEAM_ID --password <app-specific-password>"

fi

SIGN_UPDATE="$(find_sign_update)"
[[ -x "$SIGN_UPDATE" ]] || fatal "Sparkle sign_update not found. Resolve the Xcode packages first."
SPARKLE_SIGNING=(--account "$SPARKLE_ACCOUNT")
if [[ -n "$SPARKLE_KEY_FILE" ]]; then
  [[ -r "$SPARKLE_KEY_FILE" ]] || fatal "SPARKLE_KEY_FILE is not readable."
  SPARKLE_SIGNING=(--ed-key-file "$SPARKLE_KEY_FILE")
fi

gh auth status >/dev/null 2>&1 || fatal "gh CLI not authenticated. Run: gh auth login"

if [[ "$CI_RELEASE" == true ]]; then
  [[ -n "${GH_TOKEN:-}" && "$(gh api "repos/$REPO" --jq .full_name)" == "$REPO" ]] \
    || fatal "The workflow token cannot access $REPO."
else
  # Pin gh to the release account on a Mac with multiple authenticated users.
  GH_TOKEN="$(gh auth token -u "$GH_ACCOUNT" 2>/dev/null)" \
    || fatal "gh has no token for account '$GH_ACCOUNT'. Run: gh auth login -u $GH_ACCOUNT"
  [[ -n "$GH_TOKEN" ]] || fatal "gh returned an empty token for account '$GH_ACCOUNT'."
  export GH_TOKEN

  gh api "repos/$REPO" --jq '.permissions.push' 2>/dev/null | grep -qx true \
    || fatal "Account '$GH_ACCOUNT' lacks push access to $REPO."
fi

# ----- Check out what to release in the release worktree -----
log "Checking out origin/$BRANCH"
git fetch origin main "$BRANCH" --tags --quiet
if [[ ! -e "$WORKTREE/.git" ]]; then
  git worktree prune
  git worktree add --detach "$WORKTREE" "origin/$BRANCH" >/dev/null
fi
git -C "$WORKTREE" checkout --detach --force "origin/$BRANCH" --quiet
git -C "$WORKTREE" clean -fdxq
BASE=$(git -C "$WORKTREE" rev-parse HEAD)
cd "$WORKTREE"

# Verify the exact signing key against the key embedded in the shipped app.
if [[ -n "$SPARKLE_KEY_FILE" ]]; then
  PUBLIC_KEY="$(swift -e '
import CryptoKit
import Foundation
let seed = Data(base64Encoded: readLine()!)!
let key = try Curve25519.Signing.PrivateKey(rawRepresentation: seed.prefix(32))
print(key.publicKey.rawRepresentation.base64EncodedString())
' < "$SPARKLE_KEY_FILE")"
else
  GENERATE_KEYS="$(dirname "$SIGN_UPDATE")/generate_keys"
  PUBLIC_KEY="$("$GENERATE_KEYS" --account "$SPARKLE_ACCOUNT" -p)"
fi
for plist in "${INFO_PLISTS[@]}"; do
  [[ "$PUBLIC_KEY" == "$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$plist")" ]] \
    || fatal "Diffs Sparkle signing key does not match SUPublicEDKey in $plist."
done

if [[ -n "$PROMOTE_TAG" ]]; then
  promote "$PROMOTE_TAG"
  exit 0
fi

if [[ "$CI_RELEASE" == true ]]; then
  git merge-base --is-ancestor "$GITHUB_SHA" "$BASE" || fatal "The triggering commit is no longer on main."
  LATEST_TAG="$(gh release view --repo "$REPO" --json tagName --jq .tagName)"
  if git log -1 --format=%B "refs/tags/$LATEST_TAG" | grep -q '^Diffs-CI-Source: '; then
    # Publication happens before the feed lands. A retry can finish that push
    # from the immutable release tag without rebuilding or publishing again.
    if ! grep -Fq "<sparkle:shortVersionString>${LATEST_TAG#v}</sparkle:shortVersionString>" "${APPCASTS[0]}"; then
      for feed in "${APPCASTS[@]}"; do
        git cat-file -e "refs/tags/$LATEST_TAG:$feed" 2>/dev/null || continue
        git show "refs/tags/$LATEST_TAG:$feed" > .recovery-appcast.xml
        "$SIGN_UPDATE" "${SPARKLE_SIGNING[@]}" --verify .recovery-appcast.xml
        unlink .recovery-appcast.xml
      done
      log "Restoring feeds and version from $LATEST_TAG"
      git cherry-pick "refs/tags/$LATEST_TAG"
      push_to_branch
      BASE="$(git rev-parse HEAD)"
    fi
  fi
  # Neither an iOS bump nor a branch nightly's feed entry changes the Mac app.
  if git diff --quiet "refs/tags/$LATEST_TAG" "$BASE" -- . ':(exclude)iOSVersion.xcconfig' "${APPCASTS[@]/#/:(exclude)}"; then
    log "Main is already published as $LATEST_TAG"
    remove_release_worktree
    exit 0
  fi
fi

# Manual stable releases retain the iPhone compatibility check.
[[ "$NIGHTLY" == true || "$CHECK_ONLY" == true ]] || check_app_store_iphone "$BASE" "main"

if [[ "$CHECK_ONLY" == true ]]; then
  log "Release prerequisites passed for $(git log -1 --format='%h %s'). No version, build, feed, or release changed."
  remove_release_worktree
  exit 0
fi

# ----- Compute new version -----
CUR_VER=$(awk -F'= ' '/MARKETING_VERSION = /{gsub(";",""); print $2; exit}' "$PBXPROJ" | tr -d ' ')
CUR_BUILD=$(awk -F'= ' '/CURRENT_PROJECT_VERSION = /{gsub(";",""); print $2; exit}' "$PBXPROJ" | tr -d ' ')
[[ -n "$CUR_VER" && -n "$CUR_BUILD" ]] || fatal "Could not parse current version from $PBXPROJ."

IFS='.' read -r MAJ MIN PAT <<<"$CUR_VER"
MAJ=${MAJ:-0}; MIN=${MIN:-0}; PAT=${PAT:-0}

NEW_BUILD=$((CUR_BUILD + 1))
if [[ "$BRANCH" != main ]]; then
  MAIN_BUILD=$(git show "origin/main:$PBXPROJ" | awk -F'= ' '/CURRENT_PROJECT_VERSION = /{gsub(";",""); print $2; exit}' | tr -d ' ')
  FIRST_BUILD=$(((MAIN_BUILD / 1000 + 1) * 1000))
  if ((CUR_BUILD < FIRST_BUILD)); then
    NEW_BUILD=$FIRST_BUILD
    # Main keeps the patch versions until the branch is merged.
    [[ $# -gt 0 ]] || set -- --minor
  fi
fi

NEW_VER=""
case "${1:-}" in
  --major) NEW_VER="$((MAJ+1)).0.0" ;;
  --minor) NEW_VER="${MAJ}.$((MIN+1)).0" ;;
  --patch|"") NEW_VER="${MAJ}.${MIN}.$((PAT+1))" ;;
  -*) fatal "Unknown flag: $1" ;;
  *) [[ "$1" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fatal "Bad version: $1"
     NEW_VER="$1" ;;
esac
# push.sh --app-store sets the version all apps share before it pushes.
if [[ "$CI_RELEASE" == true && "$(printf '%s\n' "${LATEST_TAG#v}" "$CUR_VER" | sort -V | tail -1)" != "${LATEST_TAG#v}" ]]; then
  NEW_VER="$CUR_VER"
fi
TAG="v${NEW_VER}"

if [[ "$CI_RELEASE" == true ]]; then
  RELEASES="$(gh api --paginate --slurp "repos/$REPO/releases?per_page=100")"
  CI_MARKER="<!-- diffs-sparkle-ci: $BASE -->"
  while :; do
    CI_DRAFT="$(jq -c --arg tag "$TAG" '.[][] | select(.tag_name == $tag)' <<<"$RELEASES")"
    if ! git show-ref --verify --quiet "refs/tags/$TAG"; then
      [[ -n "$CI_DRAFT" ]] || break
      if jq -e --arg base "$BASE" --arg marker "$CI_MARKER" \
        '.draft and .target_commitish == $base and ((.body // "") | contains($marker))' <<<"$CI_DRAFT" >/dev/null; then
        break
      fi
    fi
    PAT=$((PAT + 1))
    NEW_VER="${MAJ}.${MIN}.$((PAT + 1))"
    NEW_BUILD=$((NEW_BUILD + 1))
    TAG="v${NEW_VER}"
  done
fi

CHANNEL="stable"
[[ "$NIGHTLY" == false ]] || CHANNEL="nightly"
log "Releasing $(git log -1 --format='%h %s') to the $CHANNEL channel"
log "Current: ${CUR_VER} (build ${CUR_BUILD})  →  New: ${NEW_VER} (build ${NEW_BUILD})"

git ls-remote --exit-code --tags origin "$TAG" >/dev/null 2>&1 && fatal "Tag $TAG already exists on origin."

# ----- Read deployment target for Sparkle minimumSystemVersion -----
MIN_OS=$(awk -F'= ' '/MACOSX_DEPLOYMENT_TARGET = /{gsub(";",""); print $2; exit}' "$PBXPROJ" | tr -d ' ')
MIN_OS=${MIN_OS:-26.0}

# ----- Bump version in pbxproj -----
log "Bumping version in $PBXPROJ"
python3 - "$PBXPROJ" "$NEW_VER" "$NEW_BUILD" <<'PYVERSION'
import pathlib, sys, re
path = pathlib.Path(sys.argv[1])
new_version, new_build = sys.argv[2:]
text = path.read_text()
# The app's configurations, its background host's, those of the host on its own, and of the App Store's app.
pattern = r'((?:08D10C5[67]2F64897300754649|0A7C0000000000000000(?:[AB]00[78]|C00[67])) /\* (?:Debug|Release) \*/ = \{.*?\n\t\t\};)'
def update(match):
    # Whatever they had: a merge can leave the host's behind the app's.
    config = re.sub(r'(MARKETING_VERSION = )[^;]*;', rf'\g<1>{new_version};', match[0])
    return re.sub(r'(CURRENT_PROJECT_VERSION = )[^;]*;', rf'\g<1>{new_build};', config)
text, count = re.subn(pattern, update, text, flags=re.S)
assert count == 8, 'Expected two macOS build configurations each for the app, its host, the host on its own and the App Store app'
assert text.count(f'MARKETING_VERSION = {new_version};') == 8, 'The apps and their hosts need the same version'
path.write_text(text)
PYVERSION

# ----- Build dirs -----
rm -rf "$OUT_DIR"
mkdir -p "$OUT_DIR"

# ----- Archive -----
ARCHIVE_COMMAND=(xcslot xcodebuild)
ARCHIVE_OPTIONS=(-allowProvisioningUpdates)
EXPORT_OPTIONS=(-allowProvisioningUpdates)
if [[ "$CI_RELEASE" == true ]]; then
  ARCHIVE_COMMAND=(xcodebuild)
  ARCHIVE_OPTIONS=(-onlyUsePackageVersionsFromResolvedFile)
  EXPORT_OPTIONS=()
  EXPORT_PLIST="$DIFFS_CI_EXPORT_OPTIONS"
  # Apply manual signing to the app's and its hosts' Release configurations
  # only. They share an identifier, and so a profile. Overriding signing on
  # the command line also changes Swift package resource targets.
  cp "$PBXPROJ" "$OUT_DIR/versioned.pbxproj"
  python3 - "$PBXPROJ" "$DIFFS_CI_PROFILE" <<'PYSIGNING'
from pathlib import Path
import re
import sys

path = Path(sys.argv[1])
profile = sys.argv[2]
pattern = r'((?:08D10C572F64897300754649|0A7C0000000000000000[AB]008) /\* Release \*/ = \{.*?\n\t\t\};)'

def manual_signing(match):
    config = match[0]
    for setting, value in {
        "CODE_SIGN_STYLE": "Manual",
        "CODE_SIGN_IDENTITY": '"Developer ID Application: Zabir Raihan (J52QUTREBS)"',
        "PROVISIONING_PROFILE_SPECIFIER": f'"{profile}"',
    }.items():
        config, count = re.subn(rf"({setting} = )[^;]*;", rf"\g<1>{value};", config)
        assert count == 1, setting
    return config

text, count = re.subn(pattern, manual_signing, path.read_text(), flags=re.S)
assert count == 3, "Expected the Release build configurations of the app and its hosts"
path.write_text(text)
PYSIGNING
fi
# Only Macs on the nightly channel read entries tagged with it.
CHANNEL_TAG=""
[[ "$NIGHTLY" == false ]] || CHANNEL_TAG=$'\n            <sparkle:channel>nightly</sparkle:channel>'

# Builds, notarizes and signs product $1, and adds to DMG_PATHS, ED_SIGS and NEW_ITEMS.
DMG_PATHS=()
ED_SIGS=()
NEW_ITEMS=()
package() {
  local scheme="${SCHEMES[$1]}" dmg_name="${DMG_NAMES[$1]}" feed="${APPCASTS[$1]}"
  local dir="$OUT_DIR/$scheme" dmg_path="$OUT_DIR/$dmg_name"
  local app_path app_name sig_out ed_sig len
  mkdir -p "$dir/dmg-stage"

  # ----- Archive -----
  log "Archiving $scheme"
  "${ARCHIVE_COMMAND[@]}" \
    -project "$PROJECT" \
    -scheme "$scheme" \
    -configuration Release \
    -destination 'generic/platform=macOS' \
    -archivePath "$dir/$scheme.xcarchive" \
    COMPILATION_CACHE_ENABLE_CACHING=YES \
    COMPILER_INDEX_STORE_ENABLE=NO \
    "${ARCHIVE_OPTIONS[@]}" \
    -quiet \
    archive

  # ----- Export -----
  log "xcodebuild -exportArchive"
  xcodebuild -exportArchive \
    -archivePath "$dir/$scheme.xcarchive" \
    -exportPath "$dir/export" \
    -exportOptionsPlist "$EXPORT_PLIST" \
    COMPILATION_CACHE_ENABLE_CACHING=YES \
    COMPILER_INDEX_STORE_ENABLE=NO \
    ${EXPORT_OPTIONS[@]+"${EXPORT_OPTIONS[@]}"} \
    -quiet

  # The bundle is named after PRODUCT_NAME, not the scheme.
  app_path="$(find "$dir/export" -maxdepth 1 -name '*.app' | head -1)"
  [[ -d "$app_path" ]] || fatal "Exported app missing from $dir/export"
  app_name="$(basename "$app_path" .app)"

  codesign --verify --deep --strict "$app_path"
  python3 - "$app_path" "$feed" "$NEW_VER" "$NEW_BUILD" "${DIFFS_CI_PROFILE:-}" <<'PYVERIFY'
from pathlib import Path
import plistlib
import subprocess
import sys

app, (feed, version, build, profile_id) = Path(sys.argv[1]), sys.argv[2:]
identifier, team = "com.SilverMarcs.Atrium", "J52QUTREBS"

def read(path):
    return plistlib.loads(path.read_bytes())

for bundle in (app, *app.glob("Contents/Helpers/*.app")):
    contents = bundle / "Contents"
    info = read(contents / "Info.plist")
    architectures = subprocess.check_output(
        ["lipo", "-archs", contents / "MacOS" / info["CFBundleExecutable"]], encoding="utf-8").split()
    profile = plistlib.loads(subprocess.check_output(
        ["security", "cms", "-D", "-i", contents / "embedded.provisionprofile"], stderr=subprocess.DEVNULL))
    entitlements = plistlib.loads(subprocess.check_output(
        ["codesign", "-d", "--entitlements", "-", "--xml", bundle], stderr=subprocess.DEVNULL))
    assert {"arm64", "x86_64"} <= set(architectures), (bundle, architectures)
    assert info["CFBundleShortVersionString"] == version and info["CFBundleVersion"] == build, bundle
    # The host shares the app's identity, and with it its data, permissions and keychain.
    assert info["CFBundleIdentifier"] == identifier, bundle
    assert profile["ProvisionsAllDevices"] and not profile.get("ProvisionedDevices"), bundle
    assert not profile_id or profile["UUID"] == profile_id, bundle
    assert entitlements["com.apple.developer.usernotifications.communication"], bundle
    # The data protection keychain, which holds every secret, needs the app identifier.
    assert entitlements["com.apple.application-identifier"] == f"{team}.{identifier}", bundle
assert read(app / "Contents/Info.plist")["SUFeedURL"] == f"https://raw.githubusercontent.com/SilverMarcs/Diffs/main/{feed}"
# Without a host launchd can run, nothing works.
agent = read(app / f"Contents/Library/LaunchAgents/{identifier}.host.plist")
assert agent["Label"] == f"{identifier}.host" and agent["MachServices"] == {f"{team}.{identifier}.host": True}
assert (app / agent["BundleProgram"]).is_file()
PYVERIFY
  if [[ "$CI_RELEASE" == true ]]; then
    log "Notarizing $app_name"
    ditto -c -k --keepParent "$app_path" "$dir/app.zip"
    xcrun notarytool submit "$dir/app.zip" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$app_path"
    xcrun stapler validate "$app_path"
    spctl --assess --type execute "$app_path"
  fi

  # ----- Build DMG (hdiutil; no create-dmg dependency) -----
  # LZFSE compresses smaller than zlib and mounts faster, for downloads and Sparkle updates alike.
  log "Building $dmg_name"
  cp -R "$app_path" "$dir/dmg-stage/"
  ln -s /Applications "$dir/dmg-stage/Applications"
  hdiutil create \
    -volname "$app_name" \
    -srcfolder "$dir/dmg-stage" \
    -ov -format ULFO \
    "$dmg_path" >/dev/null
  codesign --force --sign "Developer ID Application: Zabir Raihan ($TEAM_ID)" "$dmg_path"

  # ----- Notarize + staple DMG -----
  # One submission covers the DMG and the app inside it. The app itself isn't
  # stapled, so a copy dragged out of the DMG is checked online on first launch;
  # Sparkle updates aren't quarantined, so Gatekeeper doesn't check them at all.
  log "Notarizing $dmg_name (this may take several minutes)"
  xcrun notarytool submit "$dmg_path" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$dmg_path"

  # ----- Sparkle EdDSA sign -----
  log "Sparkle sign_update"
  # Found again, as the release build has resolved packages of its own by now.
  SIGN_UPDATE="$(find_sign_update)"
  [[ -x "$SIGN_UPDATE" ]] || fatal "Sparkle sign_update not found."
  sig_out="$("$SIGN_UPDATE" "${SPARKLE_SIGNING[@]}" "$dmg_path")"
  # sign_update prints e.g.: sparkle:edSignature="…" length="123"
  ed_sig=$(printf '%s\n' "$sig_out" | sed -nE 's/.*sparkle:edSignature="([^"]+)".*/\1/p')
  len=$(printf '%s\n' "$sig_out" | sed -nE 's/.*length="([0-9]+)".*/\1/p')
  [[ -n "$ed_sig" && -n "$len" ]] || fatal "Failed to parse sign_update output: $sig_out"
  "$SIGN_UPDATE" "${SPARKLE_SIGNING[@]}" --verify "$dmg_path" "$ed_sig"

  DMG_PATHS+=("$dmg_path")
  ED_SIGS+=("$ed_sig")
  NEW_ITEMS+=("$(cat <<EOF
        <item>
            <title>Version ${NEW_VER}</title>
            <pubDate>$(LC_ALL=C date -u +"%a, %d %b %Y %H:%M:%S +0000")</pubDate>${CHANNEL_TAG}
            <sparkle:version>${NEW_BUILD}</sparkle:version>
            <sparkle:shortVersionString>${NEW_VER}</sparkle:shortVersionString>
            <sparkle:minimumSystemVersion>${MIN_OS}</sparkle:minimumSystemVersion>
            <enclosure
                url="${APPCAST_BASE_URL}/${TAG}/${dmg_name}"
                length="${len}"
                type="application/x-apple-diskimage"
                sparkle:edSignature="${ed_sig}" />
        </item>
EOF
)")
}

for product in "${!SCHEMES[@]}"; do package "$product"; done
if [[ "$CI_RELEASE" == true ]]; then
  mv "$OUT_DIR/versioned.pbxproj" "$PBXPROJ"
fi

[[ "$BRANCH" != main ]] || add_feed_items

if [[ "$CI_RELEASE" == true ]]; then
  # Never base a public release on a superseded feed or overwrite another draft.
  git fetch --quiet origin main
  git merge-base --is-ancestor "$BASE" origin/main
  git diff --quiet "$BASE" origin/main -- "${APPCASTS[@]}" "$PBXPROJ" \
    || fatal "Release metadata changed during the build. Retry from current main."
  git add "$PBXPROJ" "${APPCASTS[@]}"
  git commit --quiet -m "Release $TAG" -m "Diffs-CI-Source: $BASE"
  RELEASE_COMMIT="$(git rev-parse HEAD)"

  cp "${APPCASTS[@]}" "$OUT_DIR/"
  (cd "$OUT_DIR" && shasum -a 256 "${DMG_NAMES[@]}" "${APPCASTS[@]}" > SHA256SUMS.txt)
  RELEASE_ASSETS=("${DMG_PATHS[@]}" "${APPCASTS[@]/#/$OUT_DIR/}" "$OUT_DIR/SHA256SUMS.txt")
  if [[ -n "$CI_DRAFT" ]]; then
    gh release view "$TAG" --repo "$REPO" --json isDraft,targetCommitish,body |
      jq -e --arg base "$BASE" --arg marker "$CI_MARKER" \
        '.isDraft and .targetCommitish == $base and ((.body // "") | contains($marker))' >/dev/null
    gh release upload "$TAG" --repo "$REPO" --clobber "${RELEASE_ASSETS[@]}"
  else
    printf '%s\n' "$CI_MARKER" > "$OUT_DIR/notes.md"
    gh release create "$TAG" --repo "$REPO" --draft --target "$BASE" \
      --title "Diffs $NEW_VER" --notes-file "$OUT_DIR/notes.md" --generate-notes "${RELEASE_ASSETS[@]}"
  fi

  log "Verifying uploaded draft $TAG"
  DOWNLOADED="$OUT_DIR/downloaded"
  gh release download "$TAG" --repo "$REPO" --dir "$DOWNLOADED"
  cmp "$OUT_DIR/SHA256SUMS.txt" "$DOWNLOADED/SHA256SUMS.txt"
  (cd "$DOWNLOADED" && shasum -a 256 -c SHA256SUMS.txt)
  for product in "${!SCHEMES[@]}"; do
    DOWNLOADED_DMG="$DOWNLOADED/${DMG_NAMES[$product]}"
    xcrun stapler validate "$DOWNLOADED_DMG"
    spctl --assess --type open --context context:primary-signature "$DOWNLOADED_DMG"
    "$SIGN_UPDATE" "${SPARKLE_SIGNING[@]}" --verify "$DOWNLOADED_DMG" "${ED_SIGS[$product]}"
    "$SIGN_UPDATE" "${SPARKLE_SIGNING[@]}" --verify "$DOWNLOADED/${APPCASTS[$product]}"
  done

  git push --quiet origin "$RELEASE_COMMIT:refs/tags/$TAG"
  gh release edit "$TAG" --repo "$REPO" --draft=false --latest
  push_to_branch
  FEED_COMMIT="$(git rev-parse HEAD)"
  for feed in "${APPCASTS[@]}"; do
    curl --fail --silent --show-error --retry 3 \
      "https://raw.githubusercontent.com/$REPO/$FEED_COMMIT/$feed" -o "$OUT_DIR/published-appcast.xml"
    cmp "$OUT_DIR/$feed" "$OUT_DIR/published-appcast.xml"
  done
  remove_release_worktree
  log "Published stable $TAG: https://github.com/$REPO/releases/tag/$TAG"
  exit 0
fi

# ----- Release commit, tagged before the feed reaches main -----
# A branch leaves the feed alone, which main changes with every release.
log "Committing ${TAG}"
git add "$PBXPROJ" "${APPCASTS[@]}"
git commit --quiet -m "Release ${TAG}"
RELEASE_COMMIT=$(git rev-parse HEAD)
git push --quiet origin "$RELEASE_COMMIT:refs/tags/$TAG"

# ----- GitHub release (BEFORE pushing the feed) -----
log "Creating GitHub release $TAG"
NOTES="$OUT_DIR/notes.md"
: > "$NOTES"
RELEASE_FLAGS=(--latest)
TITLE="Diffs $NEW_VER"
if [[ "$NIGHTLY" == true ]]; then
  # A pre-release, until --promote makes it the latest release.
  RELEASE_FLAGS=(--prerelease --latest=false)
  TITLE="Diffs $NEW_VER (Nightly)"
fi
gh release create "$TAG" "${DMG_PATHS[@]}" \
  --repo "$REPO" \
  --verify-tag \
  "${RELEASE_FLAGS[@]}" \
  --title "$TITLE" \
  --notes-file "$NOTES" \
  --generate-notes \
  || { git push --quiet origin ":refs/tags/$TAG"; fatal "Couldn't create the release; removed tag $TAG."; }

# ----- Push the version bump and the feeds -----
# If someone pushed while the release built, they replay on top.
push_to_branch
[[ "$BRANCH" == main ]] || publish_branch_feed

remove_release_worktree
log "Done. Released ${TAG} to the $CHANNEL channel: https://github.com/${REPO}/releases/tag/${TAG}"
if [[ "$BRANCH" != main ]]; then
  log "Make it stable later by merging $BRANCH into main."
elif [[ "$NIGHTLY" == true ]]; then
  log "Make it stable later with: $0 --promote ${TAG}"
fi
log "Run git pull in $REPO_ROOT to pick up the release commit."
