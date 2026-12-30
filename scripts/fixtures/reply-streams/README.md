# Reply streaming replay

Run `scripts/test-reply-streams.sh` from the repository root. It replays the two traces with a virtual clock and checks partial Markdown handling. No provider calls or credentials are needed.

For a side-by-side Mac preview, pass a Diffs Debug products directory exported by `xcslot xcodebuild --products-to` as `scripts/test-reply-streams.sh --preview /path/to/products/Debug`. The preview skips the initial wait. It samples changes in native Markdown text length, which can include a placeholder being replaced. These timings vary with machine load.

## What was captured

One turn per provider on 2026-12-30, with the same prompt in both files. Times are monotonic milliseconds, rounded to the nearest millisecond. Codex used an ephemeral app-server thread, timed from sending `turn/start` to `turn/completed`. Claude used a background job, timed from the `UserPromptSubmit` hook to `Stop`. Its display batches arrived in index order and their concatenation matched the final answer.

The replay models the host's 300 ms cooldown starting at first text. Deltas arriving in the same millisecond are grouped. Both columns use these snapshots. The simulation excludes history loading, transport time and the real host's cooldown phase. The preview exercises SwiftMarkdownView and the appended text fade in a pinned scroll view. It does not open a Diffs session.
