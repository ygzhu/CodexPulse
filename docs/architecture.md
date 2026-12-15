# From the composer to a local measurement

1. The [Swift launcher](../src/launcher/Launch.swift) owns a menu bar item and uses the macOS login item service on request. A login launch opens only the menu. A manual launch starts the bundled Node executable if ChatGPT is closed. Restart waits for the confirmed client to terminate and its host to exit. Cancellation, a different client launch or a 15-second timeout clears the request.
2. The [host](../src/host) starts ChatGPT with a debugging pipe, discovers desktop pages and installs the UI in an isolated script environment. Navigation creates a new environment. The host sends newline-delimited JSON to the launcher with the child PID at startup and connection states thereafter. The menu receives no session identifiers or metrics. The focused page reports success only after mounting a visible indicator and reading the matching thread. A blank chat or a closed window can leave the launcher waiting for a local conversation.
3. The [composer](../src/ui/composer.js) locates the model control inside each composer and tracks its conversation marker. It mounts a small group of buttons beside the control. It hides the matching native ring while the group is mounted. A document-level popover lets the card extend beyond the toolbar.
4. On the first focused mount for a local conversation and on hover, the host asks the [reader](../src/metrics/reader.py) for a snapshot. A request number associates each reply with its original composer. Removing a composer discards its pending reply. Open cards refresh about every four seconds. Idle windows prefer the native percentage.
5. The reader looks up the exact unarchived local user thread in SQLite. It consumes complete JSONL records and retains the offset for the last file. It rebuilds the current window from replacement history after compaction, while retaining session totals.

## Connection lifetime

On macOS 15.5, isolated launches of ChatGPT 26.1209.41427 and 26.1212.21740 kept the pipe through page reloads. Starting a second process with the same profile and a pipe caused the second process to exit. The original process remained independent. Closing an established pipe also closed the test client. The menu therefore offers a confirmed restart for an independent client and can defer its own exit until ChatGPT quits. The launcher never requests a forced quit.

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
