# T3 Code in Diffs

The host Mac runs the pinned T3 server on loopback. Every Mac, iPhone and iPad runs the same bundled client in a nonpersistent WebKit context per environment. Diffs needs no system Node.js installation. SwiftUI presents the results. **File → Open T3 Code** opens the upstream UI on the host.

## Where an operation belongs

Use `T3Action` for input to the client runtime. The shared Swift session sends requests to WebKit and decodes each `T3Update`. `HostClient` tracks which conversations and Git scopes the views follow and restores those subscriptions after reconnecting. T3 owns the resulting streams and command scheduler. `HostLink` handles native pairing, reconnection and the transition from relay to local network. The same authentication path handles both routes.

Use `HostRequest` for pairing, presence, push registration and services that depend on the Mac. These include native filesystem events, link resolution, binary media, guarded edits and worktree deletion, project decorations and scratchpads. Saved command edits and start/stop stay coordinated on the Mac. New T3 features normally need an adapter and UI, with no change to the Diffs wire format.

### Ownership of client state

| State | Owner | What Swift keeps |
| --- | --- | --- |
| Runs, history, folds, approvals, delivery, queue and steering | T3 client and server | The displayed page, local input and sends awaiting reconciliation |
| Projects, providers, model options, task status and ordering within a host | T3 shell and detail selectors | One native presentation with Mac workspace metadata |
| Git status, terminal streams and saved scripts | T3 | Visible scopes, controls and terminal rendering |
| Window and sheet state, media playback, permission prompts and device pairing | Native app | Per-device UI state and credentials |

A T3 feature enters through the shared client on each device. Use the upstream selector or command there, add the smallest needed presentation fields to the generated schema, and bind the views. Keep provider decisions and history merging in T3. Use a native host operation only when the Mac must provide a service.

`T3Session` decodes updates in order off the main actor. `T3Event` delivers the result to the local app. It has no wire encoding. `HostEvent` carries native services, including the host's workspace metadata. Either the metadata or the T3 catalog can arrive first. Each device combines them locally. Sidebar changes preserve the catalog and its decorations.

## Runtime

- `src/environment.ts` runs T3's supervisor, RPC session, shell state, server configuration subscription and command scheduler for each authenticated channel. Diffs supplies the socket and replaces a dropped native channel. The Mac persists T3's versioned shell cache. The shell uses the server's thread family and older settled capabilities.
- `src/client.ts` uses T3's project turn builder and queued settings to launch each chat with its first message. Preview and launch share the project and provider selection.
- `src/outbox.ts` connects T3 mobile's outbox manager to the shared client's delivery, thread family and retry rules. Each thread prepares one send at a time, including its uploads. Duplicate requests share the in-flight result. The server's turn queue and steer actions take over after delivery.
- The outbox lives in the WebKit session. Swift retains pending text, attachment bytes and temporary bubbles for animation and recovery. On a route change, Swift can retry a send once with the original command ID. Each transcript page includes the server queue and acknowledged prompt IDs. Unsent messages do not survive app termination.
- `src/chat.ts` and `src/mapping.ts` adapt T3's composer, queue, feed, provider and status selectors to Swift. The timeline receives collapsed T3 rows. Opening Steps requests the rows for that fold only. The T3 mobile skill scorer ranks slash suggestions in the local client.
- `src/conversations.ts` holds one subscription per open thread. T3’s timeline and text selectors distinguish a row replacement from a structural change. A new subscriber or structural change receives a complete page with the queue and acknowledgements together. Swift releases the page when the final viewer leaves. T3 decides which history to retain for a return visit.
- `src/threadSource.ts` connects T3’s thread state, detail selectors, retention policy and history controller to the native tunnel. T3 defers large blocks of completed work and turn details in bounded snapshots and older pages. Opening a fold loads its work anchors through T3’s history controller, which merges and retains the results. The native sheet can retry a failed request. Diffs coalesces updates for 32 ms at the Swift boundary. T3 controls resumption and the history cursor.
- `src/presentation.ts` defines the native presentation alongside T3's contracts. `swift.ts` generates the corresponding Swift records, enums, and composer limits. Device, preview and pull request records reuse T3 schemas. The check command validates live snapshots and transcript pages against the presentation schemas, including individual transcript blocks. The build checks literal command names against T3's client registries and RPC names and stream modes against its contracts. Review computed names and payloads separately. Regenerate `T3Contracts.swift`, `T3Defaults.swift` and the JavaScript together.
- Pending requests use T3’s provider options, decision types, draft answer validation and child request selectors. The fallback when a provider omits options follows `ComposerPendingApprovalActions`. Review those labels and scopes when upgrading.
- `src/attachments.ts` uses T3’s upload cycle. Companions forward each image separately to its signed upload path. Confirmed messages carry an image count. Visible rows fetch thumbnails through the native media cache. Lookup starts with the live thread or a bounded snapshot. For older links, the Mac checks T3 assistant messages on history and deferred work pages without expanding the local chat. User text and tool output cannot authorize file access.
- The Mac’s T3 windows use temporary browser sessions. `host/preferences.ts` runs in WebKit's isolated client world. It reads and writes T3's browser settings and resolves the confirmed audio choice using T3's web client. Only the follow-up mode and voice destination are mirrored in Diffs. The bundle exposes several web-internal helpers at build time, so renamed helpers need review on upgrades.
- `src/sidebarSource.ts` connects T3’s shell, search results, visits, thread families, and older settled pages. `src/sidebar.ts` uses T3's partition, ranking and snooze helpers. Each host's order is preserved. T3 0.1.16 can advance the update timestamp on a manual mark-unread. The tracker uses the completion time for that rewind so refocusing a visible chat leaves it unread.
- New chats use T3 project settings, carry-over, provider readiness, usage limits and checkout-specific models. The server configuration stream supplies provider changes. Workspace scans run on demand. Before launching a worktree, the client checks T3’s repository status and tracked folders and passes the project’s origin preference to T3.
- `src/voice.ts` checks the host’s OpenAI key status and transcribes signed 16-bit PCM with the T3 voice client. The native microphone sends mono audio at 16 kHz only after the user opts in. A companion uses its own session on the selected host. Diffs never reads the provider key.
- `src/webkit.ts` connects T3 to the native transport. `App/Shared/Runtime` contains the generated client and Swift bridge. Each companion subscribes to T3 itself. Project metadata from the Mac adds display paths, main checkout identities, ordering, types, icons, scratchpads and command counts.
- `App/macOS/Host/T3/T3Server.swift` verifies the pinned download, reuses a compatible server in the app's T3 home and stops only a process it started. Pairing and session revocation stay in Swift.
- `T3LocalClient.swift` connects WebKit directly to `T3Tunnel.swift` on the Mac. It provides the local shell cache, command runner, viewer scripts and short-lived media tickets. A paired client sends its frames to the same transport over the encrypted channel. Neither WebKit client receives a session bearer.
- `src/workspaceCommands.ts` uses T3's project, filesystem, terminal, VCS, review and pull request state. Git writes check the current device's T3 session grants. `src/workspace.ts` handles file and source control requests. `src/review.ts` uses T3 mobile’s diff parser and PR paging logic to provide the same rows on Mac and iOS. The shared runtime resolves project roots, reads project-relative files and follows T3’s status subscription for each visible checkout. Mac filesystem events invalidate folder listings. Each client then loads its own listing from T3.
- Commit sends the selected whole files, including both paths of a rename. T3 validates the current branch, chooses the push remote and performs fast-forward pulls. Branch history starts at the merge base. Comparisons use the current checkout and the selected base. Removing a linked worktree keeps its branch and refuses dirty or multi-repository task folders.
- T3's pull request loader fetches diffs and, where supported, individual withheld patches. If no patch is available, Diffs reconstructs one from T3's file contents RPC. No checkout of the PR branch is needed. Configure a source-control account in T3 for these operations.
- `src/projectScripts.ts` reads and updates T3 project scripts through the host session. T3 selects the primary script and supplies the effective order, including inherited scripts. Diffs retains only one-off consoles and saved commands awaiting import. A legacy default moves to the front when eligible. Import completes after T3 confirms the script list. Diffs serializes project edits. Concurrent edits from an independent client can still replace the full script list.
- `src/terminal.ts` attaches each client to the running T3 PTY for replay, output, input and clear. The Mac shares run identity and final output, coordinates restarts and installs a one-shot wrapper for exit status. The wrapper distinguishes a finished command from a shell waiting for input. Full-screen interactive terminal apps and cursor-addressed layouts are outside this view.
- T3’s notification gate decides which changes need attention. Diffs owns scratchpads, device management, notification routing and APNs. Browser and simulator streams use T3's media tickets on the host Mac.

## Pairing

Turn on remote access on the Mac. Pair each companion with a fresh link from Settings. A one-use Diffs secret authenticates the encrypted connection. The host exchanges a T3 pairing credential for a separate T3 session for that device. The companion keeps its token in Keychain. The host stores the session ID and a hash of the token. Forgetting a device closes its connections and requests T3 revocation.

The same Noise channel runs over Bonjour or the Diffs relay. After authentication, tagged frames carry T3 WebSocket and HTTP traffic. `src/http.ts` handles attachments. T3's HTTP client handles bounded snapshots, history, pull request diffs and reads the device's own session grants. T3 voice uses the same transport. `T3Tunnel.swift` restricts HTTP methods and paths, adds the paired credential only on authenticated routes and blocks redirects. JSON frames carry native Diffs services. There is no T3 Connect login or public T3 listener. Only pair devices you trust with project files, Git writes and terminal access.

Host protocol 22 requires matching host and companion builds. Upgrade both ends together. Pairing links still use version 4. Earlier pairings have no per-device T3 session and must be renewed.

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
