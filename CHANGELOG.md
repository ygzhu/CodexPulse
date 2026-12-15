# Changelog

## [0.5.0](https://github.com/ygzhu/CodexPulse/releases/tag/v0.5.0) · 2026-12-15

- Replaced the menu with a pinnable dashboard for local usage across conversations, with time ranges, token trends and model shares.
- Added an incremental SQLite cache, quota history and estimates for recent, attributed records.
- Added optional low-quota highlighting and macOS notifications.
- Added controls for individual composer icons, appearance and refresh frequency.

## [0.4.0](https://github.com/ygzhu/CodexPulse/releases/tag/v0.4.0) · 2026-12-15

- Added generation time and output tokens to message samples and input and reused tokens to request samples on the session chart.
- Added a session cache hit rate weighted by request input size. Expand the session details to inspect the totals.
- Excluded repeated completed messages with the same ID from speed statistics.

## [0.3.0](https://github.com/ygzhu/CodexPulse/releases/tag/v0.3.0) · 2026-12-15

- Standardized token counts on the context and session cards to K (1K = 1,000 tokens).
- Ranked context categories by estimated token count and highlighted the three largest.
- Added expandable message and tool breakdowns with an unclassified group for unknown tools and unmatched output.
- Added the change in measured context size, the number of compactions and the latest compaction time. Comparisons restart after compaction or a change in window capacity.

## [0.2.0](https://github.com/ygzhu/CodexPulse/releases/tag/v0.2.0) · 2026-12-15

- Added a macOS menu bar with connection status and optional launch at login.
- Added a confirmed restart for independent clients and the option to quit alongside ChatGPT.
- Added checks for the active conversation and stale replies after navigation.

## [0.1.0](https://github.com/ygzhu/CodexPulse/releases/tag/v0.1.0) · 2026-12-15

- Added hover cards for context, session statistics and recorded account limits.
- Added message speed, cache reuse, time to first token and recent trends.
- Added a macOS launcher with a debugging pipe and a compact layout for narrow composers.
- Included an interactive demo with synthetic data and local build checks.
