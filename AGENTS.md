## Releases

- A normal push to `main` releases macOS through Sparkle. Keep iOS opt-in.
- Only when the user explicitly requests iOS too, run `./scripts/push.sh --ios` from `main` instead of the normal push. For iOS alone on an already pushed revision, use `gh workflow run ios-release.yml --ref main -f sha="$(git rev-parse HEAD)"`.
- Follow [RELEASING.md](RELEASING.md). Let CI choose the version, archive and submit. Monitor the workflows independently and report macOS publication as soon as it finishes. Never cancel a pending review without explicit approval.

## Builds

- Build only the app your change reaches: `App/macOS`, `App/Host`, `App/MacShared` or `App/MacUI` → `Diffs`, which includes the background host; `App/StandaloneHost` → `StandaloneHost`, the host as an app of its own; `App/iOS` or `App/NotificationService` → `DiffsiOS`; `App/Shared` or `App/Protocol` → both. Don't build iOS for a macOS-only change.
- Don't rebuild when no source file changed since the last successful build of that scheme.
- When both schemes need a build, run them as separate commands, so the first failure shows without waiting on the second.
- Keep xcslot's own `xcslot:` lines visible (don't filter them out with `tail` or `grep`): they say when a build waited for a slot.
