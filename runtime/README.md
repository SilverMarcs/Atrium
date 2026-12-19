# T3 Code in Diffs

The Mac connects over loopback to the per-user T3 background service. Every Mac, iPhone and iPad runs the same bundled client in one nonpersistent WebKit context per app. Diffs needs no system Node.js installation. SwiftUI presents the results. **File → Open T3 Code** opens the upstream UI on the host.

## Where an operation belongs

Expose T3 actions, subscriptions and decoded state to every Apple client. Keep platform-specific presentation in the views. A paired Mac and a paired iPhone have the same role. Use the session’s permissions and the host’s responsibilities to decide which operations are allowed. Device metadata identifies the client for registration, push routing and message authorship. When adding a capability, exercise both paired clients in the companion test.

Use `T3Action` for input to the client runtime. The shared Swift session sends requests to WebKit and decodes each `T3Update`. `HostClient` tracks which conversations and Git scopes the views follow and restores those subscriptions after reconnecting. T3 owns the resulting streams and command scheduler. `HostLink` attaches native views to a channel. Each channel scopes T3’s registry, driver, supervisor and signing identity to a single platform registration. Swift passes network changes and foreground events to T3.

`HostRequest` and `HostEvent` describe in-process UI actions and events such as native file operations, window activity, and command output. The only network protocol for a companion session is T3's. All devices read project data directly from their own T3 client.

### Ownership of client state

| State | Owner | What Swift keeps |
| --- | --- | --- |
| Runs, history, folds, approvals, delivery, queue and steering | T3 client and server | The displayed page, local input and sends awaiting reconciliation |
| Projects, providers, model options, task status and ordering within a host | T3 shell and detail selectors | Generated presentation values |
| Git status, terminal streams and saved scripts | T3 | Visible scopes, controls and terminal rendering |
| Window and sheet state, media playback, permission prompts and device pairing | Native app | Per-device UI state and credentials |

A T3 feature enters through the shared client on each device. Use the upstream selector or command there, add the smallest needed presentation fields to the generated schema, and bind the views. Keep provider decisions and history merging in T3. Use a native host operation only when the Mac must provide a service.

`T3Session` decodes updates in order off the main actor. A full T3 snapshot initializes the native views. Sidebar changes and conversation updates are incremental.

## Runtime

- `src/environment.ts` runs T3's supervisor, RPC session, shell state, server configuration subscription and command scheduler. Both platforms load the live shell from T3 on connection.
- `src/client.ts` uses T3's project turn builder and queued settings to launch each chat with its first message. Preview and launch share the project and provider selection.
- `src/outbox.ts` connects T3 mobile's outbox manager to the shared client's delivery, thread family and retry rules. Each thread prepares one send at a time, including its uploads. Duplicate requests share the in-flight result. The server's turn queue and steer actions take over after delivery.
- The outbox lives in the WebKit session. Swift retains pending text, attachment bytes and temporary bubbles for animation and recovery. On a route change, Swift can retry a send once with the original command ID. Each transcript page includes the server queue and acknowledged prompt IDs. Unsent messages do not survive app termination.
- `src/chat.ts` and `src/mapping.ts` adapt T3's composer, queue, feed, provider and status selectors to Swift. The timeline receives collapsed T3 rows. Opening Steps requests the rows for that fold only. The T3 mobile skill scorer ranks slash suggestions in the local client.
- `src/conversations.ts` holds one subscription per open thread. T3’s timeline and text selectors distinguish a row replacement from a structural change. A new subscriber or structural change receives a complete page with the queue and acknowledgements together. Swift releases the page when the final viewer leaves. T3 decides which history to retain for a return visit.
- `src/threadSource.ts` connects T3’s thread state, detail selectors, retention policy and history controller to the WebKit client. T3 defers large blocks of completed work and turn details in bounded snapshots and older pages. Opening a fold loads its work anchors through T3’s history controller, which merges and retains the results. The native sheet can retry a failed request. Diffs coalesces updates for 32 ms at the Swift boundary. T3 controls resumption and the history cursor.
- `src/presentation.ts` defines the native presentation alongside T3's contracts. `swift.ts` generates the corresponding Swift records, enums, and composer limits. Device, preview and pull request records reuse T3 schemas. The check command validates live snapshots and transcript pages against the presentation schemas, including individual transcript blocks. The build checks literal command names against T3's client registries and RPC names and stream modes against its contracts. Review computed names and payloads separately. Regenerate `T3Contracts.swift`, `T3Defaults.swift` and the JavaScript together.
- Pending requests use T3’s provider options, decision types, draft answer validation and child request selectors. The fallback when a provider omits options follows `ComposerPendingApprovalActions`. Review those labels and scopes when upgrading.
- `src/attachments.ts` uses T3’s per-image upload cycle. Each device fetches signed assets from T3. AVFoundation streams and seeks using fresh media URLs. Prompt images can be resolved on earlier and deferred pages without expanding the conversation.
- The Mac’s T3 windows use temporary browser sessions. `host/preferences.ts` runs in WebKit's isolated client world. It reads and writes T3's browser settings and resolves the confirmed audio choice using T3's web client. Diffs mirrors follow-up mode, voice destination, word wrap, diff layout and interface font size. The bundle exposes several web-internal helpers at build time, so renamed helpers need review on upgrades.
- `src/sidebarSource.ts` connects T3’s shell, search results, visits, thread families, and older settled pages. `src/sidebar.ts` uses T3's partition, ranking and snooze helpers. Each host's order is preserved. T3 0.1.16 can advance the update timestamp on a manual mark-unread. The tracker uses the completion time for that rewind so refocusing a visible chat leaves it unread.
- New chats refresh the project’s optional `t3.json` checkout default when no explicit setting applies. They use T3 project settings, carry-over, provider readiness, usage limits and checkout-specific models. The server configuration stream supplies provider changes. Workspace scans run on demand. Before launching a worktree, the client checks T3’s repository status and tracked folders and passes the project’s origin preference to T3.
- `src/voice.ts` uses T3’s destination schema, host model status and cloud APIs. The client checks the destination before capture and sends signed mono 16 kHz PCM to the chosen environment. On-device transcription uses T3’s AppleSpeechEngine from the pinned source archive. The Mac follows the T3 voice grant and iOS stores a separate selection per host.
- `src/webkit.ts` uses WebKit’s WebSocket, fetch and WebCrypto APIs. `src/access.ts` uses the upstream pairing, proof, renewal and WebSocket ticket code. Swift keeps paired credentials in Keychain. A replacement pairing only replaces the saved credential after its first snapshot.
- `App/macOS/Host/T3/T3Server.swift` verifies the CLI, discovers the service with `t3 status --json` and installs it through `t3 service install`. Shutdown revokes only the local client session. Pairing and session revocation stay in Swift.
- `T3LocalClient.swift` supplies the local scoped session and terminal launcher. Every client subscribes to device state and preview events, reconciles open tabs when following a chat and requests a short-lived media ticket when displaying a viewer. The mobile and desktop interfaces share the same browser tabs and device sessions. Only the local host handles browser cleanup when a chat settles.
- `host/deviceStream.ts` runs T3's device stream client in the shared viewer on Mac, iPhone and iPad. `App/macOS/Simulator/` draws the bezel and controls. `build.ts` adds one line to that client so it presses buttons by HID usage: the host's named buttons other than Home do nothing on iOS 27.
- `src/workspaceCommands.ts` uses T3's project, filesystem, terminal, VCS, review and pull request state. Git writes check the current device's T3 session grants. `src/workspace.ts` handles file and source control requests. `src/review.ts` uses T3 mobile’s diff parser and PR paging logic to provide the same rows on Mac and iOS. The shared runtime resolves project roots, reads project-relative files and follows T3’s status subscription for each visible checkout. The local Mac also watches its filesystem. Companions request listings from T3 when opening or refreshing a folder.
- Commit sends the selected whole files, including both paths of a rename. T3 validates the current branch, chooses the push remote and performs fast-forward pulls. Branch history starts at the merge base. Comparisons use the current checkout and the selected base. Removing a linked worktree keeps its branch and refuses dirty or multi-repository task folders.
- T3's pull request loader fetches diffs and, where supported, individual withheld patches. If no patch is available, Diffs reconstructs one from T3's file contents RPC. No checkout of the PR branch is needed. Configure a source-control account in T3 for these operations.
- `src/projectScripts.ts` reads and updates T3 project scripts. T3 selects the primary script and supplies the effective order, including inherited scripts. `src/projectCommands.ts` combines scripts with live terminal metadata. Saved scripts belong to the project. Running one uses T3’s idle-terminal selection, checkout, environment and shell input helpers for the active chat. Unsaved console names are session-local.
- `src/terminal.ts` attaches visible terminals to T3 for replay, output, input and clear. For one-off input only, the Mac installs the one-shot shell beside T3’s keybindings file. Both clients launch it through the same T3 PTY API. Hidden terminals have no Diffs bell alerts.
- `src/stash.ts` runs T3’s web prompt stash store in a separate content world on the existing client web view. Offline edits use a temporary view. `PromptStash.swift` imports the old WebKit stash or legacy files once, then saves T3’s v2 document atomically on the device.
- `src/notifications.ts` uses T3’s notification gate. The Mac checks current T3 session labels before sending alerts to the [push Worker](../relay/README.md).

## Pairing

The host runs `t3 connect link --headless` in its own T3 home, opens the official device sign-in and requests `t3 service restart` after checking for active work. T3 installs cloudflared and reports the managed HTTPS endpoint and reachability. Turning remote access off invokes `t3 connect unlink`.

Scan in Diffs or paste a direct T3 Connect HTTPS pairing URL. The fragment carries the single-use token. Links generated in Diffs also include the environment ID, host name, symbol and public notification identifier. Use a Diffs-generated code for iOS push notifications. Treat the whole URL as a secret. A companion verifies the endpoint and registers its own key through T3. It reconnects with the saved DPoP credential. The Mac lists and revokes sessions through the T3 CLI. An existing Diffs relay pairing cannot be reused.

Companions have broad project and terminal access. The Mac keeps the additional T3 permissions for device approval settings and tunnel status. Use an isolated T3 home for tests. The automated companion test uses real WebKit clients and a local proxy, with no cloud account or external tunnel.

## Build and test

Xcode uses the checked-in bundles in `App/Shared/Runtime/Generated` and `App/macOS/Host/T3/Generated`. Edit the TypeScript here, then regenerate the bundles. From the repository root on an Apple silicon Mac with Node.js 22.18+ and npm, run one of these commands.

| Command | Result |
| --- | --- |
| `npm --prefix runtime run build` | Verify upstream source, commands and RPC methods, then rebuild the shared client, preferences bridge, viewers and license notices. |
| `npm --prefix runtime test` | Exercise the current bundles without rebuilding. |
| `npm --prefix runtime run check` | Build and run the tests. |

Each command installs locked dependencies in a disposable directory. To reuse a local copy of the pinned source archive, append `-- --archive /absolute/path/to/source.tar.gz` to the build or check command. The build verifies its SHA-256 before extraction.

Tests compile the Swift host and companion runner with Xcode's Swift compiler and run WebKit against a real T3 server. The runner uses a flat resources directory, disposable T3 homes and local Git repositories. Node drives the tests and scripted provider. The host and companion processes launch with Node absent from their PATH. Set `DIFFS_TEST_CLI` to the absolute path of a verified T3 executable to skip the server download.

## Updating T3

1. Update the version and trusted hashes in `App/macOS/Host/T3/T3Release.json`. Match the upstream dependencies in this folder's package and lock files.
2. Run `npm --prefix runtime run check` and review changes to the generated bundles.
3. Review changes to payloads and presentation in the adapters. Build both Apple targets. Pair a companion and check streaming, reconnect, notifications, and revocation before release.

New instances, models and state supported by the existing mappings flow through automatically. New UI, renamed contracts and semantic changes need review. Host and companion releases should use compatible T3 versions.
