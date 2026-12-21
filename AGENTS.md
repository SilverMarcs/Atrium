## Releases

- A normal push to `main` releases macOS through Sparkle. Keep iOS opt-in.
- Only when the user explicitly requests iOS too, run `./scripts/push.sh --ios` from `main` instead of the normal push. For iOS alone on an already pushed revision, use `gh workflow run ios-release.yml --ref main -f sha="$(git rev-parse HEAD)"`.
- Follow [RELEASING.md](RELEASING.md). Let CI choose the version, archive and submit. Monitor the workflows independently and report macOS publication as soon as it finishes. Never cancel a pending review without explicit approval.
