# Diffs

Diffs is a native client for [T3 Code](https://github.com/pingdotgg/t3code) for Mac, iPhone and iPad. T3 runs locally on the Mac and manages projects, providers, conversations and tool activity.

## Getting started

1. Use an Apple silicon Mac with macOS 26 or later. Diffs runs without a system Node.js installation. Your chosen provider may have its own dependencies.
2. Open `Atrium.xcodeproj` in Xcode and run the `Atrium` scheme. On first launch Diffs downloads the pinned T3 executable and verifies its checksum.
3. Choose **File → Open T3 Code** to configure providers or import projects. Add a project and start a chat in Diffs.

**Settings → General → Open T3 Settings** opens provider and permission settings in a separate window. Project defaults take precedence. The Mac’s send mode follows T3’s local follow-up preference. T3 doesn’t publish that preference to companions, so iOS uses T3’s default (Steer).

On Mac, choose a transcription destination in **Settings → General → Open T3 Settings → Voice**. On iPhone and iPad, open the task list title menu and choose **Settings → Transcription** to select a destination per host. Device transcription keeps audio on the device. Host models run on the selected host. Cloud destinations send audio through the host to the selected provider. Provider credentials stay with T3.

## Local Mac development on the t3 branch

Run `make run` from the checkout to build and restart Diffs T3. Use `make mac-debug` to build without restarting. The command uses xcslot when installed and Xcode directly otherwise. If the Mac uses a different Apple Development team, set it once per clone with `git config --local diffs.team YOUR_TEAM_ID`. Keep that team consistent for Keychain access.

The Mac Debug scheme uses `com.SilverMarcs.DiffsT3` and skips Sparkle updates. Mac Release still uses the original Diffs identity. Each Mac creates its own T3 environment. Pair each one separately with the same iPhone and select **All Hosts** to see both. Pull the latest branch changes and run `make run` on each Mac to update it.

## Remote access

1. On the host Mac, enable **Settings → Remote → Allow remote access**. Diffs uses T3’s installer and sign-in flow. Finish the account approval in your browser. Diffs restarts its local T3 server.
2. Choose **Pair Device**. Each link works once for five minutes. If T3 just provisioned the address, allow time for DNS to update before creating the link.
3. On iPhone or iPad, run the `AtriumiOS` scheme and scan the code in Diffs. On another Mac, choose **Settings → Remote → Connect to Another Mac…** and paste the link. Only the host signs in to T3 Connect.
4. Keep Diffs running on the host. You can close the window. Quit, sleep or loss of the host’s network interrupts access. Revoke individual devices under **Settings → Remote**.

On a paired Mac, open a chat on the host and choose **Browser** or **Simulator** from the new tab menu. Both run on the host. Finish browser and device setup in T3 Code on that Mac.

Previous Diffs relay and earlier Diffs T3 preview pairings need a fresh link. T3 Connect links from T3 also work for chat. Pair from Diffs to include the notification key for iOS alerts. A paired device can run commands and operate on projects as your Mac user. Only pair devices you trust. The [notification Worker](relay/README.md) delivers iOS pushes separately. Deploy it and configure APNs to receive alerts while the app is suspended.

## Projects and drafts

The project list and saved scripts come from T3. Diffs no longer stores extra project types, icons or ordering. The prompt stash uses T3’s on-device store across projects. The Mac imports existing scratchpad drafts on first use and leaves the original data intact. Stashed prompts stay on the device where you saved them.

## Commands

Saved commands are T3 project scripts. Run follows T3’s primary script selection and order, including inherited defaults. Each client can attach to a running T3 terminal for output and input. Save a script in T3 to keep it for later.

## Source control

T3 runs Git operations on the host Mac. Select whole files when committing. A selected file includes all its changes, including any edits left unstaged in another app. Branch history and comparisons use the current checkout. Diffs keeps the branch when you remove a linked worktree.

## Project layout

- `App/Shared` contains the SwiftUI chat and project views, client state and the shared runtime bridge.
- `App/macOS` contains the desktop shell, editor, inspector and Mac services. The generated T3 preferences bridge and viewers live in `App/macOS/Host/T3/Generated`.
- `App/iOS` contains the native companion and its notification handling.
- [runtime](runtime/README.md) contains the shared TypeScript client, build tools and integration tests.
- [relay](relay/README.md) contains the APNs notification Worker.

See [third-party notices](THIRD_PARTY_NOTICES.md) and [release instructions](RELEASING.md).
