# macOS releases

Pushes to `main` trigger the [Stable Sparkle release workflow](.github/workflows/sparkle-release.yml).
It uses Xcode 27.2 on GitHub's `xcode-27` runner. The release script runs with
`--ci --force`, so publishing does not wait for an iPhone App Store update.

The workflow builds the current `main`, increments the macOS patch version and
build number, and signs and notarizes the universal app and DMG. It publishes
`Diffs.dmg`, a signed `appcast.xml` with release notes, and `SHA256SUMS.txt`.
The background host is also released on its own, as `DiffsHost.dmg` with
`appcast-host.xml`, always at the same version.
The draft's downloaded assets must match the local hashes and signatures
before the release becomes public.

The background host stays on the version it runs until nothing would be cut
off, so for a while an updated app talks to the previous release's host. Only
add to what they say to each other, never change or remove it, and make new
fields of an existing message optional, as the other side may not send them.

Hosts up to 1.5.1 take the App Store's Diffs, which brings no host, for the
Diffs before 1.4, and wait for it to quit. Release a newer `DiffsHost.dmg` on
Stable before that app goes live.

Installed clients continue to read `appcast.xml` from `main`. The version and
feed are committed and pushed after the release goes public. The workflow uses
the built-in GitHub token with `contents: write`, so that push does not start
another release. The release tag records the source and generated metadata.

GitHub serializes releases and can coalesce pending pushes. Re-running a
published build skips publication or finishes pushing its feed. A retry can
replace assets in its own untagged draft. Tags and drafts for other builds
remain reserved. If a manual release changes the version or feed during the
archive, retry the workflow against current `main`.

## Signing configuration

Set these encrypted GitHub Actions repository secrets. Use the existing Diffs
Sparkle key and Developer ID identity so installed copies can verify updates.

| Secret | Value |
| --- | --- |
| `DIFFS_CERTIFICATE_P12` | Base64 of the Developer ID identity's PKCS#12 export |
| `DIFFS_CERTIFICATE_PASSWORD` | Password for that PKCS#12 export |
| `DIFFS_MAC_PROFILE` | Base64 of the manually managed Diffs Developer ID profile for all devices |
| `DIFFS_NOTARY_API_KEY` | App Store Connect API key used by notarization |
| `DIFFS_NOTARY_KEY_ID` | Notarization API key ID |
| `DIFFS_NOTARY_ISSUER_ID` | Notarization API issuer ID |
| `DIFFS_SPARKLE_PRIVATE_KEY` | Exported Sparkle key for `com.SilverMarcs.Atrium.sparkle` |

Use a manual `MAC_APP_DIRECT` profile for `com.SilverMarcs.Atrium` with the
communication notifications entitlement. The app, the background host inside
it and the host on its own share the identifier, the profile and the version. Runner credentials live in a
temporary Keychain and protected files. The cleanup step removes both.

## Monitor and retry

```sh
gh run list --workflow sparkle-release.yml
gh run view RUN_ID --log-failed
gh run rerun RUN_ID
```

The workflow can also be dispatched manually from `main`. For nightly builds
or promotion, use `scripts/release.sh --help`. Let any running workflow
finish before starting a manual release.

## Nightly releases from a branch

```sh
./scripts/release.sh --nightly --branch BRANCH
```

This releases the pushed branch to Macs set to Nightly in Settings → Updates.
Its version bump goes to the branch, and only its feed entry to `main`, in a
commit that skips the stable workflow. The first one takes the next minor
version and a build number in the next thousand, so stable releases from `main`
don't replace it. When merging `main` into the branch, keep the branch's
version and build number.

To make it stable, merge the branch into `main` with a merge commit.
`--promote` refuses a release whose source isn't on `main`. A branch that is
dropped instead leaves its Nightly Macs to reinstall the stable release by hand.

## Optional App Store release

Ordinary pushes to `main` release macOS through Sparkle only. To also submit
the iOS app and the Mac app for the App Store (`DiffsStore`) for review, run
this **instead of** `git push` from the main checkout with the intended
changes committed and GitHub CLI authenticated.

```sh
./scripts/push.sh --app-store
```

The flag first gives every app the same new version, in a commit of its own:
the next patch, or the one named after it (`--app-store 2.1.0`). The push starts
Sparkle, which releases a version that's already ahead of the latest release as
it is, and the command dispatches the [App Store workflow](.github/workflows/app-store.yml)
for the pushed SHA. It returns after dispatch. The workflows have
separate concurrency groups, so later pushes cannot cancel a submission.

For the **App Store only** or to retry, check the current `main` commit and
dispatch a fresh run for that revision. Pull any bot commits first. Re-running
an old Actions job can reference the commit before the version bump.

```sh
git pull --ff-only
gh workflow run app-store.yml --ref main -f sha="$(git rev-parse HEAD)"
gh run list --workflow app-store.yml
gh run watch RUN_ID --exit-status
```

The workflow checks App Store Connect for Diffs (`6765783787`), where both
apps are one listing with a version for each platform.

- **Both** take the project's version. `iOSVersion.xcconfig`, shared by the iOS
  app and notification service, is set to it in a commit pushed with the
  built-in GitHub token, which doesn't trigger Sparkle.
- **A platform is skipped** with a warning when that version is already live, or
  when a review is under way or was rejected. That one stays in place and the
  other is still released.

Keep **Diffs iOS App Store** (scheme `DiffsiOS`) and **Diffs Mac App Store**
(scheme `DiffsStore`) in Xcode Cloud configured for manual starts on `main`,
archiving `Diffs.xcodeproj` for App Store distribution. Xcode Cloud assigns the
build numbers. A Mac build's number must be higher than every earlier one's,
across versions; if it isn't, raise Next Build Number under Xcode Cloud →
Settings in App Store Connect.

CI reuses a matching run or starts a new one, both for the same commit. It
verifies the commit, app, platform, version and processed build. It tags the
iOS source as `ios/VERSION-BUILD` for the manual Sparkle compatibility check. If
the branch moved before checkout, inspect the new revision before dispatching
again.

For a new version CI copies the previous listing metadata, localized What's New
and release setting. It can resume a draft. Check the submission IDs and
`WAITING_FOR_REVIEW` (or `IN_REVIEW`) in the job log.

The job uses the three existing `DIFFS_NOTARY_*` App Store Connect secrets.
The key must be able to start Xcode Cloud builds and submit Diffs for review.
Run `python3 scripts/app_store_release.py --check` with an authenticated local
`asc` to read the proposed versions and check Cloud access without writing.
