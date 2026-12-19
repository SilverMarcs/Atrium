# Diffs

Diffs is a native client for [T3 Code](https://github.com/pingdotgg/t3code) for Mac, iPhone and iPad. T3 runs locally on the Mac and manages projects, providers, conversations and tool activity.

## Getting started

1. Use an Apple silicon Mac with macOS 26 or later. Diffs runs without a system Node.js installation. Your chosen provider may have its own dependencies.
2. Open `Atrium.xcodeproj` in Xcode and run the `Atrium` scheme. On first launch Diffs verifies the pinned T3 download and uses `t3 service install` if needed.
3. Choose **File → Open T3 Code** to configure providers or import projects. Add a project and start a chat in Diffs.

**Settings → General → Open T3 Settings** opens provider and permission settings in a separate window. Project defaults take precedence. The Mac’s send mode follows T3’s local follow-up preference. T3 doesn’t publish that preference to companions, so iOS uses T3’s default (Steer).

On Mac, choose a transcription destination in **Settings → General → Open T3 Settings → Voice**. On iPhone and iPad, open the task list title menu and choose **Settings → Transcription** to select a destination per host. Device transcription keeps audio on the device. Host models run on the selected host. Cloud destinations send audio through the host to the selected provider. Provider credentials stay with T3.

## Local Mac development on the t3 branch

Run `make run` from the checkout to build and restart Diffs T3. Once launchd manages T3, quitting Diffs, rebuilding and installing Sparkle updates leave the service and tunnel running. Use `make mac-debug` to build without restarting. The command uses xcslot when installed and Xcode directly otherwise. If the Mac uses a different Apple Development team, set it once per clone with `git config --local diffs.team YOUR_TEAM_ID`. Keep that team consistent for Keychain access.

The Mac Debug scheme uses `com.SilverMarcs.DiffsT3` and skips Sparkle updates. Mac Release still uses the original Diffs identity. Each Mac creates its own T3 environment. Pair each one separately with the same iPhone and select **All Hosts** to see both. Pull the latest branch changes and run `make run` on each Mac to update it.

## Moving to the background service

An older Diffs build may still own its server. Finish work before quitting that build for the first time. Diffs reuses the existing T3 home, including the database, environment identity and device sessions. No import or re-pairing is required for current T3 Connect pairings.

T3 supports one launch agent per macOS user. A fresh Diffs installation connects to an existing service. If Diffs already has a different environment, it reports both paths and leaves them intact. Standalone servers continue under their original launcher. Diffs never downgrades T3. It accepts compatible protocol versions and offers a separate service upgrade for an incompatible older Diffs service once turns are idle. Finish terminal work before accepting the restart.

## Remote access

1. On the host Mac, enable **Settings → Remote → Allow remote access**. Diffs uses T3’s installer and sign-in flow. Finish the account approval in your browser. Finish active work before linking. T3 restarts the service to activate the tunnel.
2. Choose **Pair Device**. Each link works once for five minutes. If T3 just provisioned the address, allow time for DNS to update before creating the link.
3. On iPhone or iPad, run the `AtriumiOS` scheme and scan the code in Diffs. On another Mac, choose **Settings → Remote → Connect to Another Mac…** and paste the link. Only the host signs in to T3 Connect.
4. Keep the Mac awake and online. Keep Diffs open for iOS push alerts. You can close its window. Revoke individual devices under **Settings → Remote**.

Finish browser and device setup in T3 Code on the host Mac. Open an existing project chat and choose **Browser** or **Simulator** from the **…** menu on iPhone and iPad, or the new tab menu on a paired Mac. Both run on the host. Going back to the chat on iPhone or iPad leaves the remote session open.

Previous Diffs relay and earlier Diffs T3 preview pairings need a fresh link. T3 Connect links from T3 also work for chat. Pair from Diffs to include the notification key for iOS alerts. A paired device can run commands and operate on projects as your Mac user. Only pair devices you trust. The [notification Worker](relay/README.md) delivers iOS pushes separately. Deploy it and configure APNs to receive alerts while the app is suspended.

## Projects and drafts

The project list and saved scripts come from T3. Diffs no longer stores extra project types, icons or ordering. The prompt stash uses T3’s on-device store across projects. Diffs imports its previous stash into T3’s WebKit localStorage on first use and leaves the original file intact. The Mac can also import older scratchpad drafts. Stashed prompts stay on the device where you saved them.

## Commands

Saved commands are T3 project scripts. Run follows T3’s primary script selection and order, including inherited defaults. Each client can attach to a running T3 terminal for output and input. Save a script in T3 to keep it for later.

## Source control

T3 runs Git operations on the host Mac. Select whole files when committing. A selected file includes all its changes, including any edits left unstaged in another app. Branch history and comparisons use the current checkout. Diffs keeps the branch when you remove a linked worktree.

## Project layout

- `App/Shared` contains the SwiftUI chat and project views, client state and the shared runtime bridge.
- `App/macOS` contains the desktop shell, editor, inspector and Mac services. The T3 preferences bridge lives in `App/macOS/Host/T3/Generated`. Both viewer scripts ship with the client in `App/Shared/Runtime/Generated`.
- `App/iOS` contains the native companion and its notification handling.
- [runtime](runtime/README.md) contains the shared TypeScript client, build tools and integration tests.
- [relay](relay/README.md) contains the APNs notification Worker.

See [third-party notices](THIRD_PARTY_NOTICES.md) and [release instructions](RELEASING.md).
