# Diffs

Diffs is a native client for [T3 Code](https://github.com/pingdotgg/t3code) for Mac, iPhone and iPad. T3 runs locally on the Mac and manages projects, providers, conversations and tool activity.

## Getting started

1. Use an Apple silicon Mac with macOS 26 or later. Diffs runs without a system Node.js installation. Your chosen provider may have its own dependencies.
2. Open `Atrium.xcodeproj` in Xcode and run the `Atrium` scheme. On first launch Diffs downloads the pinned T3 executable and verifies its checksum.
3. Choose **File → Open T3 Code** to configure providers or import projects. Add a project and start a chat in Diffs.

**Settings → T3 Code** shows live provider status and the T3 default permission mode for new chats. Project defaults take precedence. Choose **Open T3 Settings** to open the full T3 settings in a separate window. The Mac’s send mode also follows T3’s follow-up preference.

For optional dictation, go to **Settings → T3 Code → Open T3 Settings → Voice** on the host Mac. Choose OpenAI as the transcription destination and configure the key there. On iPhone and iPad, enable **Dictate with OpenAI** in Hosts. On a paired Mac, confirm the destination before recording. The host sends audio to OpenAI through T3 and inserts the result into the draft. Diffs leaves any older Keychain entry untouched.

Use matching host and companion builds for project metadata, attachments and chat controls. For iPhone or iPad, run the `AtriumiOS` scheme. To pair another Mac, iPhone or iPad, enable remote access on the host Mac and use a fresh pairing link from Settings. Devices paired before the T3 migration need to pair again.

## Commands

Saved commands are T3 project scripts. Run follows T3’s primary script selection and order, including inherited defaults. One-off consoles stay local to Diffs. The native terminal shows text and accepts input through T3.

## Source control

T3 runs Git operations on the host Mac. Select whole files when committing. A selected file includes all its changes, including any edits left unstaged in another app. Branch history and comparisons use the current checkout. Diffs keeps the branch when you remove a linked worktree.

## Project layout

- `App/Shared` contains the SwiftUI chat and project views, client state and the shared runtime bridge.
- `App/macOS` contains the desktop shell, editor, inspector and Mac services. The generated T3 preferences bridge and viewers live in `App/macOS/Host/T3/Generated`.
- `App/iOS` and `App/NotificationService` contain the companion and its push extension.
- [runtime](runtime/README.md) contains the shared TypeScript client, build tools and integration tests.
- [relay](relay/README.md) carries encrypted device connections and push notifications.

See [third-party notices](THIRD_PARTY_NOTICES.md) and [release instructions](RELEASING.md).
