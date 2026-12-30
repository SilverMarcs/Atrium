## Releases

- A normal push to `main` releases macOS through Sparkle. Keep the App Store opt-in.
- Only when the user explicitly requests the App Store too, run `./scripts/push.sh --app-store` from `main` instead of the normal push. It submits both the iOS and the Mac app for review. For the App Store alone on an already pushed revision, use `gh workflow run app-store.yml --ref main -f sha="$(git rev-parse HEAD)"`.
- Follow [RELEASING.md](RELEASING.md). Let CI choose the version, archive and submit. Monitor the workflows independently and report macOS publication as soon as it finishes. Never cancel a pending review without explicit approval.

## Builds

- Build only the app your change reaches: `App/macOS`, `App/Host`, `App/MacShared` or `App/MacUI` → `Diffs`, which includes the background host; `App/StandaloneHost` → `StandaloneHost`, the host as an app of its own; `App/iOS` or `App/NotificationService` → `DiffsiOS`; `App/Shared` or `App/Protocol` → both. Don't build iOS for a macOS-only change.
- `DiffsStore` is the Mac app for the App Store, from the same files: sandboxed, without Sparkle or the background host. Build it too when a change touches Sparkle, `APP_STORE`, `HostLauncher`, entitlements or the project file.
- Don't rebuild when no source file changed since the last successful build of that scheme.
- When both schemes need a build, run them as separate commands, so the first failure shows without waiting on the second.
- Keep xcslot's own `xcslot:` lines visible (don't filter them out with `tail` or `grep`): they say when a build waited for a slot.

## To do

- Stream browser and simulator tabs to iPhone and iPad. The host already runs both, so it encodes their pictures as H.264, only when they change, and takes touches and typing back. Use a connection of its own so video never holds up chat, and drop to the newest picture when the viewer falls behind. Connect directly on the same network, else through the relay. The relay's free Cloudflare plan is shared by every user and is limited by messages, not data: move it to the paid plan and cap streaming before releasing this. Later, let a phone load the Mac's `localhost` sites itself through a tunnel.
