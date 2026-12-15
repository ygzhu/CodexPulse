# Security and privacy

Codex Pulse is an unofficial desktop enhancement. The launcher starts the installed ChatGPT executable with a private debugging pipe. Access to that pipe is powerful enough to inspect and control the app. Only run source or binaries you trust.

- The host attaches to the main frame of `app://-/index.html` pages. It loads local scripts in an isolated JavaScript world. The DOM is shared with the host application, so card contents can be visible to that page.
- The readers open `~/.codex/state_5.sqlite` in read-only mode and trust the rollout paths recorded there. The composer requests a thread by ID or asks for a new-chat quota lookup. The host sends the active thread UUID to the local launcher when connected so the panel can select quota records. Treat local Codex files as sensitive.
- The reader processes message bodies and tool output locally. Its response includes aggregate counts, the thread ID, model name, timing samples and quota snapshots. Tool groups use a fixed list of public labels. Other tool names, call IDs and tool arguments stay in the reader. The project adds no telemetry endpoint.
- For the unreleased v0.6.0 source build, Cargo fetches the [locked dependencies](src/metrics/Cargo.lock) from the configured Rust registry. The app bundles `Contents/Resources/bin/pulse-core`, which includes the tokenizer vocabulary. Both the resident `reader` command and the single-query `history` command communicate locally through standard input and output. ChatGPT continues to make its own requests.

## Dashboard data on your Mac

The panel aggregates local user conversations across accounts, including archived threads. Anyone who can view the panel can see usage patterns and model names. An unconfirmed quota snapshot can belong to a different account. Attribution uses the recorded conversation creator and does not authenticate the current login.

The history reader stores `~/Library/Caches/io.github.ygzhu.codex-pulse/history.sqlite`. It contains file metadata and offsets, hashes of record identifiers and file boundaries, model names, timestamps, token counts, durations and quota samples. The cache omits chat text, tool arguments, tool output, titles and log paths. Hashes can still link repeated activity. Keep the database private. To clear it, quit Codex Pulse and remove only its cache directory. The next refresh rebuilds it from the available logs.

macOS user defaults hold display and reminder settings. Notification deduplication uses a hash of the creator account and user IDs, the window length and reset time. Clearing the cache leaves those preferences in place. Optional notification previews may reveal the remaining percentage and quota period.

## Reporting a vulnerability

Use GitHub's private vulnerability reporting option under **Security** if enabled. If unavailable, open a minimal issue requesting a private contact channel. Leave technical details out of that issue. Never post raw logs, databases, cookies, API keys, full debug traffic or private conversations.
