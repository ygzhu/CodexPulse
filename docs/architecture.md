# From the composer to a local measurement

Codex Pulse v0.6.0 packages the [Rust core](../src/metrics/Cargo.toml) at `Contents/Resources/bin/pulse-core`. Its `reader` and `history` commands exchange one JSON object per line over standard input and output.

1. The [Swift launcher](../src/launcher/Launch.swift) owns a menu bar item and a [pinnable panel](../src/launcher/PulsePanel.swift). A login launch starts only the menu bar app. A manual launch starts the bundled Node executable if ChatGPT is closed. Restart waits for the confirmed client to terminate and its host to exit. Cancellation, a different client launch or a 15-second timeout clears the request.
2. The [host](../src/host) starts ChatGPT with a debugging pipe, discovers desktop pages and installs the UI in an isolated script environment. Navigation creates a new environment. The launcher sends display settings to the host over standard input. The host reports the child PID at startup and connection states thereafter. Only a connected session supplies the active conversation UUID to the launcher for quota selection.
3. The [composer](../src/ui/composer.js) locates the model control and tracks its conversation marker even if all three custom icons are hidden. Enabling the context icon replaces the native ring. Narrow toolbars group enabled cards under their first icon. A document-level popover lets the card extend beyond the toolbar.
4. The host keeps one [`pulse-core reader`](../src/metrics/src/reader.rs) process running. It requests a summary when a local conversation first gains focus. A request number associates each reply with its original composer. Removing a composer discards its pending reply. Open cards refresh every 4 seconds by default. Idle windows prefer the native percentage.
5. The reader looks up the exact unarchived local user thread in SQLite. It consumes complete JSONL records and retains the offset for the last file. Compaction resets the active window and preserves session totals.

## On-demand context details

The ring percentage, session statistics and quota readings come from the logs. Opening the context card requests `details: true`. If a summary request is still in flight, the card can display its recorded total and then request the breakdown while the card remains open.

The reader tracks a separate offset for category counts. It uses the `o200k_base` vocabulary embedded by `tiktoken-rs` to count new text only through the request associated with the latest measurement. Tool results arriving after that request count toward a later measurement. After compaction the next breakdown starts with the replacement history.

After 60 seconds without a detail request, the reader releases the tokenizer and keeps the active window's counts. On macOS it then asks the allocator to return unused pages to the system via `malloc_zone_pressure_relief`. It loads the tokenizer again when new text needs counting.

## Connection lifetime

On macOS 15.5, isolated launches of ChatGPT 26.1209.41427 and 26.1212.21740 kept the pipe through page reloads. Starting a second process with the same profile and a pipe caused the second process to exit. The original process remained independent. Closing an established pipe also closed the test client. The menu therefore offers a confirmed restart for an independent client and can defer its own exit until ChatGPT quits. The launcher never requests a forced quit.

## Dashboard history and reminders

The [monitor](../src/launcher/UsageMonitor.swift) runs [`pulse-core history`](../src/metrics/src/history.rs) for each refresh. This command reads a single query, writes the aggregate result and exits. It uses the same local SQLite cache as v0.5.0. The panel and composer share a 4, 15, 30 or 60 second interval. Closing the panel stops history polling unless reminders are enabled and a current thread is connected. Background polling then uses the longer of the selected interval and 30 seconds.

- **Scope** · The reader queries all local `thread_source = 'user'` threads in the current macOS user's index across accounts, including archived threads. It skips unavailable logs and excludes records explicitly assigned to a different thread. The panel reports unavailable log counts.
- **Storage** · A separate SQLite [cache](../SECURITY.md) keeps file positions and measurements. Unchanged files skip parsing. Appends resume at the last complete line. Replacements, truncations and changes to the saved boundary trigger reindexing. Removed logs drop out of the cache on refresh.
- **Ranges** · Today groups by local hour. Seven and thirty days include today and group by local calendar day. All history groups by month. Only intervals with request data appear. The selector leaves quota windows unchanged.
- **Totals** · Requests require a response ID and nonnegative integer input and output counts. Repeated response IDs within a thread count once. The dashboard sums input plus output by model and counts threads with eligible requests. Cached tokens are a subset of input. Cache rate uses the sums for requests with valid cache counts. Speed uses completed message samples independently, so older logs may contribute speed without request totals.
- **Quota** · The reader prefers the active, unarchived conversation and otherwise uses the latest available local sample. Only an active thread with both creator account and user IDs qualifies as attributed. These IDs describe the recorded conversation and do not check the current sign-in. Trends use up to 60 points from the same thread, window length and reset time.
- **Forecast** · An attributed sample must be less than 30 minutes old with a future reset. At least three points must span ten minutes with falling or flat remaining percentages and a net decline. The panel projects the average drop per hour from the first and last points. The daily budget divides the remaining percentage by the days until reset when at least a day remains.
- **Alerts** · Reminders are opt-in and require the same attribution and freshness checks as forecasts. No trend is needed. At or below the configured threshold the menu bar icon changes color. Optional macOS notifications require separate permission and are limited to one per recorded owner, window length and reset cycle.

## Metrics

| Display | Source and interpretation |
| --- | --- |
| Context | Last recorded total tokens divided by the model window. After compaction, a window-only measurement can lack an input/output split. |
| Window change | Difference between adjacent measured totals with equal capacity. Repeated usage updates without a new request are ignored. Compaction clears the comparison and rebuilds the estimates from replacement history. The session keeps its compaction count and latest event time. |
| Categories | Local `o200k_base` token estimates of visible text, each divided by the full window size. Omitted content, images and truncation can change the total. |
| Expanded rows | Messages split by speaker. Tool calls and results use public tool labels, joined by `call_id` within the current window. Unknown labels and unmatched results remain unclassified. Each row shows up to three groups plus a combined remainder. The small bars use the row estimate as their denominator. |
| Latest cache hit rate | Cached input divided by input in the latest measured window. New input equals input minus cached input. Missing cache data displays as a dash. |
| Session cache hit rate | Sum of cached input divided by sum of input. Only the first request record for each nonempty response ID is considered, even when it lacks cache data. Both counts must be integers with positive input and cached input between zero and input. Missing or invalid samples contribute to neither sum. Compaction and model changes preserve both sums. |
| Speed | Completed assistant message tokens divided by elapsed generation time. Includes progress messages and excludes intervals shorter than 250 ms. When a message ID is available, only the first valid sample for that ID counts. Average speed divides total sampled tokens by total sampled time. Peak is the highest message average. |
| Chart | The latest 14 valid samples per series on a shared time axis. The dashed line marks the arithmetic mean of the plotted speeds. Hover shows either message duration and output or request input and cached input. The reader never pairs these records by timestamp. |
| Turns and requests | Distinct started turn IDs and model response IDs. The cumulative token counter prefers the recorded thread total. It can include repeated input across requests. |
| First token | Time to first token from the latest completed turn, if present. |
| Quota | The latest recorded Codex limits for the thread. A new chat shows the latest local snapshot. The marker represents the fraction of time left in the window. A refresh reads the logs again. |

## Local UI demo

From the repository root run `/usr/bin/python3 -m http.server 8000 --bind 127.0.0.1`. Open [the three cards](http://127.0.0.1:8000/docs/demo/) or [the interactive toolbar](http://127.0.0.1:8000/docs/demo/composer.html) in a Chromium browser. Stop the demo with Ctrl+C. These pages use synthetic data and the production UI scripts. They do not connect to ChatGPT.
