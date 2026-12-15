# From the composer to a local measurement

1. The [Swift launcher](../src/launcher/Launch.swift) waits for an existing client to quit if requested. It runs the Node executable shipped with ChatGPT.
2. The [host](../src/host) starts ChatGPT with a debugging pipe, discovers desktop pages and installs the UI in an isolated script environment. Navigation creates a new environment.
3. The [composer](../src/ui/composer.js) locates the model control inside each composer and tracks its conversation marker. It mounts a small group of buttons beside the control. It hides the matching native ring while the group is mounted. A document-level popover lets the card extend beyond the toolbar.
4. On hover the host asks the [reader](../src/metrics/reader.py) for a snapshot. A request number associates each reply with its original composer. Removing a composer discards its pending reply. Open cards refresh about every four seconds. Idle windows prefer the native percentage.
5. The reader looks up the exact unarchived local user thread in SQLite. It consumes complete JSONL records and retains the offset for the last file. It rebuilds the current window from replacement history after compaction, while retaining session totals.

## Metrics

| Display | Source and interpretation |
| --- | --- |
| Context | Last recorded total tokens divided by the model window. After compaction, a window-only measurement can lack an input/output split. |
| Categories | Local `o200k_base` token estimates of visible text, each divided by the full window size. Omitted content, images and truncation can change the total. |
| Cache reuse | Cached input divided by input for a measured request. New input equals input minus cached input. |
| Speed | Completed assistant message tokens divided by elapsed generation time. Includes progress messages and excludes intervals shorter than 250 ms. Average speed divides total sampled tokens by total sampled time. Peak is the highest message average. |
| Chart | The latest 14 valid samples per series on a shared time axis. The dashed line marks the arithmetic mean of the plotted speeds. Requests and messages can occur at different times. |
| Turns and requests | Distinct started turn IDs and model response IDs. The cumulative token counter prefers the recorded thread total. It can include repeated input across requests. |
| First token | Time to first token from the latest completed turn, if present. |
| Quota | The latest recorded Codex limits for the thread. A new chat shows the latest local snapshot. The marker represents the fraction of time left in the window. A refresh reads the logs again. |

## Local UI demo

From the repository root run `/usr/bin/python3 -m http.server 8000 --bind 127.0.0.1`. Open [the three cards](http://127.0.0.1:8000/docs/demo/) or [the interactive toolbar](http://127.0.0.1:8000/docs/demo/composer.html) in a Chromium browser. Stop the demo with Ctrl+C. These pages use synthetic data and the production UI scripts. They do not connect to ChatGPT.
