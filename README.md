# <img src="docs/images/pulse.png" width="40" align="center" alt=""> Codex Pulse

**English** · [简体中文](README.zh-CN.md) · [All three cards](docs/images/en/preview.png) · [How it works](docs/architecture.md) · [MIT](LICENSE)

See context usage, output speed, cache hits and remaining quota without leaving your Codex conversation. Hover next to the model picker in ChatGPT or open the macOS menu bar dashboard to review usage on your Mac or a remote Linux host.

![English preview of the menu bar dashboard, preferences and three composer cards](docs/images/en/hover.gif)

*This [16-second preview](docs/images/en/hover.gif) uses sample data. [View the Chinese demo](docs/images/zh-CN/hover.gif).*

**Language** · Switch between English and Simplified Chinese in **Preferences → Language**. The app remembers your choice and updates Analytics, the menu bar and composer cards immediately. [See the Chinese controls](README.zh-CN.md).

## Analytics

Select **Analytics** in the menu bar panel. The window opens on **This Mac**. Choose an authorized Linux host or **All machines** to request live usage over SSH. Paused and unavailable machines stay out of totals. Check the footer for omissions, then use **Refresh** (⌘R) after reconnecting.

Compare today, 7 days, 30 days or a custom range of up to 366 days in the Mac’s time zone. Open a project to see its trend and model mix. **Models** shows cache hit rate, generation speed and time to first token when samples are available. **Activity** covers the last 52 weeks. Token counts use K (1K = 1,000). The first read rebuilds the local index from available logs.

## Try it

Codex Pulse is an independent launcher. It requires Apple Silicon, macOS 14 or later and a compatible ChatGPT installation at `/Applications/ChatGPT.app`. Desktop updates can change the UI structure and local log formats.

**[v0.9.0](https://github.com/ygzhu/CodexPulse/releases/tag/v0.9.0) is the current download.** It supports local conversations and [remote Linux hosts](#remote-linux-hosts). The app runs without Node.js, Python or Xcode Command Line Tools.

### Download for Apple Silicon

For v0.9.0, launch and connection tests used an isolated profile on macOS 15.5 with ChatGPT 26.1212.21740.

Download the app ZIP and its `.sha256` file from [v0.9.0](https://github.com/ygzhu/CodexPulse/releases/tag/v0.9.0). In the download directory, run `shasum -a 256 -c Codex-Pulse-v0.9.0-arm64.zip.sha256` and check for `OK`. Unzip the app, move **Codex Pulse.app** to `~/Applications` and open it. The build uses an ad hoc signature and has no Apple notarization. If macOS blocks it, follow the source build instructions below.

### Build from source

To build **v0.9.0** from source, install Xcode Command Line Tools and stable Rust through `rustup`. Swift checks the composer scripts using JavaScriptCore. Get the source via **Code → Download ZIP** or clone this repository. Run these commands from the project root.

```sh
./scripts/prepare.sh
./scripts/check.sh
./scripts/install.sh
open "$HOME/Applications/Codex Pulse.app"
```

The first command needs internet access on the Mac. It adds both Linux musl targets to the active Rust toolchain, downloads and verifies Zig for cross-compilation in `.build/`, and fetches the dependencies pinned in [Cargo.lock](src/metrics/Cargo.lock). The second builds an ad hoc signed app and runs the checks, including synthetic tests using `/usr/bin/python3` from the developer tools. Installation targets your own Applications folder and refuses to replace an existing copy.

### Launch Codex Pulse

Opening **Codex Pulse** manually starts ChatGPT with the indicators if the client is closed. Click the waveform in the menu bar for connection status and actions.

- **Client not running** · Choose **Start with enhancements** to open the client. Quitting ChatGPT leaves Codex Pulse in the menu bar.
- **Restart required** · An independent launch or an update that starts a new process needs a restart. Finish your work, choose **Restart with enhancements…** and confirm a normal quit. Select **Later** to defer. If you cancel the quit in ChatGPT, choose **Cancel restart** in the panel. The request expires after 15 seconds.
- **Waiting for a conversation** · Open a Codex conversation. **Client connected** appears once Codex Pulse reads the matching conversation. Reloading a page in the same process reinstalls the indicators.
- **Open Codex Pulse at login** · Off by default. When enabled, only the menu bar app starts at login. Follow the link to System Settings if macOS requires approval.
- **Quit Codex Pulse** · Disconnecting the pipe can close the client. Choose **Quit with ChatGPT** to keep the connection until you quit ChatGPT. You can cancel this choice in the panel.

## Remote Linux hosts

**Each host needs its own approval.** Use a Linux x86_64 or aarch64 host already configured in Codex with a trusted SSH alias. The Mac must be able to connect without a password prompt. The remote account needs a writable home directory that allows execution, a standard shell and [command-line utilities](docs/troubleshooting.md#ssh). The Linux host can be offline from the internet.

1. Start ChatGPT through Codex Pulse. Open a remote conversation and hover over an indicator. Check the SSH alias, then click **Authorize and install…**. You can also choose one machine under **Preferences → Remote machines**.
2. Confirm the alias in the native Mac dialog. **Automatically update the component on this machine** is checked by default on first approval. Choose **Authorize and install** to install the bundled reader in `~/.local/share/codex-pulse/bin/pulse-core` on that host. No sudo, daemon or extra listening port is needed.
3. Look for the SSH alias on each card. The dashboard defaults to **Follow chat**. Select **This Mac** or an authorized host under **Source** to inspect just that machine. Switching the dashboard source leaves the composer attached to its conversation.

The Mac checks the installed binary when opening an SSH session. If automatic updates are enabled, it uploads the bundled version when the file is missing or differs. With updates off, approve the replacement manually. Changes to the alias, SSH host key or login need verification and fresh approval. See [SSH troubleshooting](docs/troubleshooting.md#ssh) before approving a changed destination.

### Offline hosts

The header reports the ChatGPT connection. **Source** shows the SSH status separately. After a failure, select **Reconnect**, switch away and back, or choose **Use this Mac** to view local usage. Pulse keeps the selected source during an outage. Under **Manage hosts** or **Preferences → Remote machines**, use **Test connection** to check SSH and the approved identity without deploying anything. **Pause** stops SSH access and keeps the grant and cached totals. **Resume** allows connections again.

After a successful dashboard read, the Mac keeps the last summary for that host and time range. Offline summaries show their capture time, session and model request counts, token use, model totals, speed and cache hits. They exclude quotas and never trigger alerts. Ranges refer to the capture date. An empty range can be selected even if another range has cached data. A host that has never returned data to this version has no offline summary.

## Menu bar dashboard

<img src="docs/images/en/dashboard.png" width="360" alt="Dashboard showing quota windows, usage totals, a token chart and model shares with synthetic data">

Click the waveform to open or close the panel. Pin it to keep it visible and drag the header to move it. Press **Esc** to close it. The gear opens settings for login, appearance, individual composer icons and refresh intervals of 4 (default), 15, 30 or 60 seconds.

- **Usage** · Choose today, the last 7 or 30 days, or all available history. Totals span accounts and include archived user conversations in the selected machine’s Codex index. Its time zone sets the day boundaries. Other machines, subagents and unreadable logs are excluded. Older logs without individual request records may contribute speed samples but no token totals. Hover over the chart for input, output and cached input. Expand **Model usage** for each model's share.
- **Quota left** · Expand to see the trend for the recorded reset window. Check the source and time. **Unverified** can refer to a previous account. Remote quota readings require a record from the active conversation on that machine. Forecasts require a fresh, attributed record and at least three samples spanning ten minutes with a net decline and no increase. The history selector does not change the quota window.
- **Quota alerts** · Off by default. Enable menu bar highlighting and choose a threshold (default 20% remaining). macOS notifications require a separate switch and permission. Alerts require a connected conversation with both creator account and user IDs, a record less than 30 minutes old and a future reset. With the panel closed, background polling runs only for connected conversations with reminders enabled, at most once every 30 seconds.

## Read the indicators

| Hover over | What you can inspect |
| --- | --- |
| Context ring | Window usage, estimated text categories, remaining space, cached input and new input |
| Speedometer | Model, turns, requests, cumulative tokens, response speed, cache reuse and time to first token |
| Concentric circles | Recorded quota windows, remaining percentages, reset times and a usage pace marker |

Hold the pointer over an icon for about 200 ms. Move into the card to expand rows or inspect chart points. Move away or press **Esc** to close it. In narrow layouts, the first enabled icon opens tabs for the enabled cards. Token counts use K, where 1K equals 1,000 tokens.

The context card can show the recorded total while the reader estimates categories. The reader releases the tokenizer after 60 seconds of inactivity and keeps the counts for the current window. The remote session card can also request tokenization when a measured speed is unavailable. **Latest speed (est.)** uses the latest eligible assistant text and recorded duration. Estimates never contribute to averages, peaks, charts or dashboard metrics.

The context card ranks categories by estimated tokens and numbers the top three. Expand **Messages** to compare user and assistant text, or **Tool calls** and **Tool output** to see the largest tool groups. Unrecognized tools and unmatched results count toward **Unclassified**.

**Change** shows the change between consecutive recorded window totals with the same capacity. Compaction resets the comparison. The card shows the compaction count and the latest recorded time when available.

Hover over the blue line for generation time, output tokens and speed for one completed assistant message. The green line shows input tokens, reused tokens and the cache hit rate for one model request. Each series has its own timestamps and up to 14 samples.

The session card shows the latest measured request's hit rate and the session rate separately. The session rate divides total cached input by total input across requests with valid cache data. Expand **More stats** for both totals. Quota snapshots can be stale or belong to an earlier account. See [metric definitions](docs/architecture.md#metrics) for the calculations.

## Privacy and trust

Codex Pulse starts ChatGPT with a Chrome DevTools Protocol pipe. This connection can control the client, so review the [host code](src/metrics/src/bridge.rs) before running it. Codex Pulse opens no TCP debugging port, leaves the ChatGPT bundle intact and requires no Accessibility permission.

The reader processes message and tool text on the machine that holds the logs. For remote conversations the Mac sends the thread ID and query over SSH and receives statistics and metadata. Codex Pulse has no telemetry or external analytics service. ChatGPT retains its own network behavior. See [security notes](SECURITY.md).

## Remove or update

Codex Pulse checks GitHub for a stable release daily by default. In **Preferences → Software updates** you can disable automatic checks, check manually, read release notes or skip a version. The menu bar panel shows a small notice when an update is available. **Later** hides it until the next check. A manual check includes skipped versions.

Finish active tasks and quit ChatGPT while leaving Codex Pulse open. Select **Download and install…** and confirm. The app verifies a [signed checksum](SECURITY.md#mac-app-updates), replaces the app and exits. Open Codex Pulse again. Settings, SSH grants and usage caches stay in place. For older versions or manual installation, follow the steps below.

In **Preferences → Remote machines**, **Forget machine…** clears the Mac grant and offline summaries without connecting to Linux. A host still configured in Codex remains available for fresh approval. **Revoke and uninstall…** also attempts to remove the verified remote executable. Both leave remote history and Codex logs intact. See [security notes](SECURITY.md#remote-access).

Disable launch at login, finish active tasks, quit ChatGPT and Codex Pulse, then move `~/Applications/Codex Pulse.app` to the Trash. To update, install the new app. To remove the local usage index, delete only `~/Library/Caches/io.github.ygzhu.codex-pulse/` while Codex Pulse is closed. A subsequent refresh rebuilds it from available logs. Leave `~/.codex` intact. See [security notes](SECURITY.md) for what the index stores.

[Help](docs/troubleshooting.md) · [Contributing](CONTRIBUTING.md) · [Changes](CHANGELOG.md) · [Third-party notices](THIRD_PARTY_NOTICES.md)

## Credits

The interaction design draws inspiration from [agy-powertools](https://github.com/WhiteBr1ck/agy-powertools) and [codex-context-used-meter](https://github.com/Minghou-Lei/codex-context-used-meter). The tool reads records produced by [Codex](https://github.com/openai/codex). OpenAI does not maintain or endorse this project.
