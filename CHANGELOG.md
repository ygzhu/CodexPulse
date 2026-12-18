# Changelog

## [0.9.0](https://github.com/ygzhu/CodexPulse/releases/tag/v0.9.0) · 2026-12-18

- Added a native Analytics window with date comparisons, project details, model performance and a 52-week activity heatmap.
- Combined usage from authorized machines on demand with duplicate detection and visible exclusions.
- Added English and Simplified Chinese switching across the app and composer cards.
- Reused release notes for the same version and added a tagged changelog fallback when GitHub limits access to release notes.

## [0.8.1](https://github.com/ygzhu/CodexPulse/releases/tag/v0.8.1) · 2026-12-18

- Added separate SSH and client connection states, connection tests, explicit reconnect, pause and resume, local forgetting and quick switching to Mac usage.
- Added timestamped offline remote summaries by host and period, with session and model request counts. Cached data cannot trigger quota reminders.
- Distinguished unreachable hosts, authentication failures and identity changes. Retired hosts can be forgotten without opening SSH.
- Merged the desktop bridge and local conversation reader into one Rust process. Local history queries still run on demand. Existing per-host SSH approvals and remote controls remain available.
- Replaced Swift Charts with SwiftUI paths for token and quota trends. Repeated clicks on the open composer card now preserve its contents and scroll position.
- Added daily and manual stable release checks, release notes, skip and reminder controls, and confirmed installation with Ed25519 and SHA-256 verification.

## [0.7.0](https://github.com/ygzhu/CodexPulse/releases/tag/v0.7.0) · 2026-12-16

- Added per-host SSH approval through a native Mac dialog, with optional automatic updates, revocation and removal of the remote executable. The app bundles Linux x86_64 and aarch64 readers.
- Added SSH source labels to the composer and a dashboard selector for the active conversation, the Mac or one authorized host. Remote history follows the host’s calendar. Remote quota data comes only from the active conversation.
- Added an estimated recent speed for eligible remote messages when measured speeds are missing. Averages, peaks and charts continue to use measured samples.

## [0.6.0](https://github.com/ygzhu/CodexPulse/releases/tag/v0.6.0) · 2026-12-15

- Moved conversation and dashboard statistics to a bundled Rust executable. The app no longer needs Python, Xcode Command Line Tools or a separate vocabulary file at runtime.
- Added on-demand tokenization for the context card. It can show recorded usage while estimating categories. The reader reuses counts for the active window and releases the tokenizer after 60 seconds without detail requests.
- Avoided redundant dashboard redraws when statistics stay unchanged. Quota checks still run on every refresh.
- Kept the existing dashboard cache, preferences and permission requirements.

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
