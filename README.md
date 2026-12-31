# Diffs

A native macOS workspace for Codex, Claude and Antigravity tasks, built with SwiftUI.
Work across projects with native chat, a command runner, an editor, and a Git inspector.

[Download for macOS](https://github.com/SilverMarcs/Diffs/releases/latest) · [Get the iOS app](https://apps.apple.com/app/id6765783787)

<img width="1587" height="1103" alt="Screenshot 2026-10-24 at 12 02 11 PM" src="https://github.com/user-attachments/assets/9b29ada6-0e59-4e28-be14-bacceb16ab31" />
<img width="1587" height="1103" alt="Screenshot 2026-10-24 at 12 02 27 PM" src="https://github.com/user-attachments/assets/f88a530c-90c6-4442-9fb0-5422793b146c" />


## iOS Companion App

<img width="200" alt="03F071A0-1450-4507-8983-D16029B95B31_4_5005_c" src="https://github.com/user-attachments/assets/c70cb85b-61d4-4995-9e0e-907e8fef7665" />
<img width="200" alt="9E09C3BA-0DEE-4EF6-8BF2-7B2DFB561098_4_5005_c" src="https://github.com/user-attachments/assets/43744c37-65b2-4147-b130-a520f919a497" />
<img width="200" alt="AB2F2D08-7041-40A5-8C38-6030BA92F3C1_4_5005_c" src="https://github.com/user-attachments/assets/3e43aa2f-5a95-4213-a043-e566545e95a4" />
<img width="200" alt="881C4A0E-665A-4C1A-9683-D78FC5698FF0_4_5005_c" src="https://github.com/user-attachments/assets/b8efb99c-0d15-4167-8887-9286b8fc47fa" />

## Features

- Codex, Claude and Antigravity tasks grouped by project
- Native chat, with any conversation one click away in your terminal app, attached to the same running session
- Streaming replies, images, mid-turn guidance, and native approval/question controls
- Saved commands per project that run on its host, with their output, replies and keys from the Mac or iPhone
- Built-in text editor with syntax highlighting
- Git changes, diffs, branches, and worktrees

## Hosts and clients

Every Mac running Diffs is a host. The host alone touches projects, Git, files and the agent integrations; everything else, including the Mac's own window, is a client of it. The Mac's UI talks to its own host over XPC, and to other hosts (another Mac's Diffs) through the same end-to-end encrypted relay the iOS app uses. Clients stay connected to all their hosts at once and show every host's tasks in one list, which the host menu filters. Commands run on their host, a conversation opens in a terminal only on its own host, and files on another host are read-only.

Clients offer the agents their host reports as available, so hosts can retire a provider without requiring every client to update first. Retired-provider requests from an older client fail without disconnecting it; saved threads for other providers are preserved. Updated clients also ignore unsupported-provider rows from older hosts while keeping their supported tasks.

### The background host

The host is a program of its own, `Diffs.app/Contents/Helpers/DiffsHost.app`, which launchd runs from login, so agents, commands and the iPhone carry on with the Mac app quit, crashed, updating or never opened. Opening Diffs once sets it up; macOS lists it under Login Items & Extensions.

- **One host at a time.** It holds a lock on its data folder. A second one waits, as does the first one after an update from a version that ran its host in the app.
- **It comes back.** launchd restarts it after a crash. Claude and Codex agents run apart from it and carry on; Antigravity turns, commands, side chats, recordings and browser tabs end with it.
- **Updates wait for work.** An update replaces the app at once, and the host moves to the new version once nothing it would end is open or running. Claude and Codex turns don't hold it back. Until then the new app talks to the old host, so what they say to each other (`MacRequest`, `MacEvent`) only ever grows.
- **It shows in the menu bar**, with the chats at work and Check for Updates, unless that's off in Settings → Background.
- **Stop Everything**, in the Diffs menu and Settings → Background, or Quit in the menu bar item, ends every agent, command and the host. It stays stopped, also at login, until Diffs is opened again. Quitting Diffs itself leaves the host running.
- **Only Diffs reaches it.** Both ends have the system check that the other is Diffs, signed by the same team, so there's nothing to pair.
- **It also comes on its own**, as `Diffs Host.app` (`DiffsHost.dmg`), for a Mac only used from other devices. Opening it sets it up, and its window has remote access and pairing. It updates itself. A Diffs installed later takes over with the host it brings.
- **Diffs for the App Store brings none.** It's the `DiffsStore` target: the same app in the sandbox, without Sparkle or a host, so it needs `Diffs Host.app`.
- **The demo needs none either.** **Try the Demo**, offered while nothing is connected, plays sample chats and projects from memory (`App/Shared/Demo`).
- **The Mac stays awake** while remote access is on, with Diffs open or not.
- **Browser and simulator tabs** run in the host, which sends the app live pictures of them and takes the user's input.

Turn on remote access in Settings → Remote, then scan the pairing QR code with an iPhone or paste the pairing link into Settings → Remote on another Mac.

### Dictation

Choose **Settings → General → Dictation → Download Model** on your Mac, or **Download Model** in the standalone Diffs Host window. The optional English TinyASR model and voice detector come from Telegram’s Hugging Face repository (35 MB download, 40 MB installed). Choose **Remove Model** to turn off dictation on that host and delete the files.

The Mac uses its own host for dictation. On iPhone and iPad, the microphone appears in chats on a connected host with the model installed. **Settings → Dictation** shows each host’s status. Tap the microphone to record, then tap it again to insert the text or press Send to finish and send. Recordings stop after four minutes.

The finished clip travels over XPC on the Mac or the existing end-to-end encrypted connection from a paired device, directly on the local network when available and through the relay otherwise. The host transcribes it in memory. If the connection fails, you can retry or discard the recording in the composer.

Only the host targets link the universal static library in `Vendor/TinyASR`. Run `scripts/build-tinyasr.sh` to rebuild it from the pinned upstream source. Run `scripts/test-dictation.sh` to check model download, transcription and removal in an isolated directory.

## What Diffs tells agents

Diffs appends a short, fixed set of instructions to every session it runs (Claude's system prompt, Codex's developer instructions, the system prompt Antigravity appends for a new conversation): showing images as Markdown pointing at files on the Mac, asking for secrets with `request_secret`, and, with Visualizations on in Settings → Integrations, pages (charts, diagrams, mockups) written to an HTML file, checked with `preview_page` and shown inline with `show_page`. The private WebKit preview returns a screenshot, height and horizontal overflow at the requested width. Agents check desktop and phone layouts before publishing. Preview assets must be embedded in the HTML. Agents revise a page by editing its file, not rewriting it; the host copies the file the first time it reads each reply that shows it (Application Support `Pages/`, dropped after 30 days), so earlier replies keep their versions. Pages that older chats wrote as fenced HTML blocks still show. Each chat keeps the instructions it was created with on every resume, relaunch and fork, so it stays in the cached prompt prefix; the switches in Settings → Integrations change new chats' instructions, take tools away from every agent at once, and give them to chats as they start or reconnect.

HTML pages load images on demand from their task folder and any absolute image folder explicitly written as a quoted path ending in `/` in the page, such as `const base='/path/to/images/';`. This lets JavaScript construct filenames and switch content without listing every image in advance. Individually referenced images outside those folders also remain supported. The host records each page's image scope once, checks canonical paths to prevent traversal or symlink escapes, and uses the existing image size limits and client cache. Image requests include the page key; Markdown and older clients retain their existing transcript-based access. Folder authorization avoids evaluating JavaScript, enumerating directories, or bundling unused images. Local image files must remain on the host for later viewing.

## Agents working together

The host runs one MCP server with one set of tools, and what a caller may use depends on its credential, checked both when it lists the tools and when it calls one.

- **Agents Diffs runs** use the `diffs` MCP server on the agent bridge, Diffs’ loopback endpoint, with the bridge's token: Claude through `--mcp-config`, Codex through each thread's config and Antigravity through each session's MCP servers. Diffs tells which session a call comes from: Claude's PreToolUse hook names the tool call, and Codex's and Antigravity's call metadata name their thread. With the Orchestrator on in Settings → Integrations, they get `list_projects`, `list_sessions`, `read_session`, `start_session`, `send_prompt`, `respond`, `stop_session`, `update_session`, `fork_session` and `delete_session`: a session one starts is listed under it, its result comes back as a message that wakes it, its questions are passed up, a follow-up to a working session waits for its turn, and stopping one stops the sessions working for it. They always get `request_secret`, and `preview_page` and `show_page` while Visualizations is on.
- **ChatGPT** connects through the MCP gateway at `https://atrium-relay.lynksphere.com/mcp`, a stateless part of the relay Worker with OAuth. Install the connector in ChatGPT, open Diffs from its sign-in page and approve the connection: the Mac pairs ChatGPT as a device that can only use the tools, turns on remote access, and hands the gateway its token, sealed into ChatGPT's OAuth tokens. Each MCP request then reaches the Mac through its relay room like an iPhone, encrypted from the gateway to the Mac; the gateway itself reads ChatGPT's requests. When approving, the user picks Full Access, Supervised (what it hands work to asks before edits and commands, and it can't approve tool runs) or Read Only. ChatGPT never gets `preview_page`, `show_page` or `request_secret`, and what it starts is listed under its name. Removing it in Settings → Remote revokes it. Agents on the Mac likewise never hand work to a session with broader permissions than their own.

## Requirements

- macOS 26.0+

Each provider requires its CLI to be installed separately. Codex conversations use its shared app-server and item events. Claude conversations use `--bg`, a local supervisor connection, and authenticated HTTP hooks delivered directly to Diffs. Antigravity conversations use `agy acp`, its Agent Client Protocol server, which Diffs runs as one child process for all of them. After five minutes with nothing running, Diffs stops it to free its memory, and starts it again for the next prompt or change. What ACP lacks, forking, rewinding, renaming and deleting conversations, Diffs asks of the server's own local language server, as Antigravity's terminal app does; side chats are forks Diffs deletes when they end. Its permission modes are the ones Antigravity's ACP server offers, plus Full Access, which runs in Antigravity's Default mode while Diffs approves every tool request.

## Simulator tabs

Enable **Settings → Integrations → Simulator**, then choose **+ → Simulator** in a local mobile project. Apple simulators use the selected Xcode. For Android, install Android Emulator and SDK Platform-Tools and create a virtual device in Android Studio’s Device Manager. Diffs checks `ANDROID_HOME`, `ANDROID_SDK_ROOT`, `~/Library/Android/sdk` and Homebrew’s Android SDK locations.

The first Android connection downloads [scrcpy-server 4.0](https://github.com/Genymobile/scrcpy/releases/tag/v4.0) from GitHub and verifies its SHA-256. Diffs runs it inside the emulator and decodes the video on the Mac. You can attach to a running emulator or boot one in the tab. Closing the tab leaves the emulator running. Choose **Shut Down** to stop it.

Agents use the same `simulator_list`, `simulator_open`, `simulator_snapshot`, `simulator_wait_for`, `simulator_act`, `simulator_record` and `simulator_close` tools on both platforms. Pass the listed ID unchanged as `udid`, including the `android:` prefix and the AVD name’s casing. Use the Android package name for `bundle_id` when launching an app and for `app` when waiting for it. Android adds `back` and `recents` to the button actions.

## Repository layout

- `App/Protocol`, compiled into everything: what hosts and clients say to each other and the encrypted channels they say it over.
- `App/Shared`, compiled into both apps: `Client` connects to hosts and keeps what each one reports; the rest is SwiftUI shared by both apps.
- `App/Host`, the background host: projects, Git, files, the agent integrations, the tools agents use, and the server clients reach it through.
- `App/macOS`, the Mac app, a client of the hosts. `App/macOS/HostLink` starts and reaches the one on its own Mac.
- `App/MacShared`, compiled into the Mac app and the host: the link between them.
- `App/StandaloneHost`, what the host has on top when it's an app of its own: its window and updates. `App/MacUI` is what that shares with the Mac app: setting the host up with launchd, remote access settings and Sparkle.
- `App/iOS`, the iPhone and iPad app, a client of the hosts it pairs with; `App/NotificationService` is its push extension.
- `relay`, the Cloudflare Worker: relay rooms, APNs pushes and ChatGPT's MCP gateway. `npm run check` type-checks it.
- `scripts`, for running, checking and releasing the apps. `scripts/test-background-host.sh` checks the host's life under launchd with a copy of Diffs of its own.

Debug builds are `com.SilverMarcs.Atrium.hostA`, with their own host, data and pairings next to an installed Diffs. launchd starts the host, so a Debug app hands it the `DIFFS_*`, `CLAUDE_CONFIG_DIR` and `CODEX_HOME` variables it was launched with, and restarts it when they change.

## License

[MIT](LICENSE)
