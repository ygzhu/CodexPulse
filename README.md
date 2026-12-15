# <img src="docs/images/pulse.png" width="40" align="center" alt=""> Codex Pulse

[简体中文](README.zh-CN.md) · [All three cards](docs/images/preview.png) · [How it works](docs/architecture.md) · [MIT](LICENSE)

Codex Pulse is an independent macOS launcher for Codex in ChatGPT. Hover beside the model picker for the current conversation, or click the menu bar waveform for usage across local conversations. The interface is in Simplified Chinese.

![Menu bar dashboard, quota forecasts, preferences and the three composer cards](docs/images/hover.gif)

*This [16-second demo](docs/images/hover.gif) uses synthetic data.*

## Try it

Codex Pulse requires Apple Silicon, macOS 14 or later and a compatible ChatGPT installation at `/Applications/ChatGPT.app`. Desktop updates can change the UI structure and local log formats.

**v0.6.0** includes a Rust reader for conversation and dashboard metrics. The app runs without Python or Xcode Command Line Tools.

### Download for Apple Silicon

Launch and connection tests used an isolated profile on macOS 15.5 with ChatGPT 26.1212.21740.

Download the app ZIP and its `.sha256` file from [v0.6.0](https://github.com/ygzhu/CodexPulse/releases/tag/v0.6.0). In the download directory, run `shasum -a 256 -c Codex-Pulse-v0.6.0-arm64.zip.sha256` and check for `OK`. Unzip the app, move **Codex Pulse.app** to `~/Applications` and open it. The build uses an ad hoc signature and has no Apple notarization. If macOS blocks it, follow the source build instructions below.

### Build from source

To build **v0.6.0** from source, install Xcode Command Line Tools and stable Rust (`rustc` and `cargo`). The checks use Node.js 20 or later on your PATH or the Node executable bundled with ChatGPT. Get the source via **Code → Download ZIP** or clone this repository. Run these commands from the project root.

```sh
./scripts/prepare.sh
./scripts/check.sh
./scripts/install.sh
open "$HOME/Applications/Codex Pulse.app"
```

The first command fetches the Rust dependencies pinned in [Cargo.lock](src/metrics/Cargo.lock). The second builds an ad hoc signed app and runs the checks, including synthetic tests using `/usr/bin/python3` from the developer tools. Installation targets your own Applications folder and refuses to replace an existing copy.

### Launch Codex Pulse

Opening **Codex Pulse** manually starts ChatGPT with the indicators if the client is closed. Click the waveform in the menu bar for connection status and actions.

- **客户端未运行** · Choose **启动 ChatGPT 并启用增强** to open the client. Quitting ChatGPT leaves Codex Pulse in the menu bar.
- **需要重新启动客户端** · An independent launch or an update that starts a new process needs a restart. Finish your work, choose **重新启动并启用增强…** and confirm a normal quit. Select **稍后** to defer. If you cancel the quit in ChatGPT, choose **取消重启** in the panel. The request expires after 15 seconds.
- **等待本地会话** · Open a local Codex conversation. **已连接** appears once Codex Pulse reads the matching conversation. Reloading a page in the same process reinstalls the indicators.
- **登录时启动 Codex Pulse** · Off by default. When enabled, only the menu bar app starts at login. Follow the link to System Settings if macOS requires approval.
- **退出 Codex Pulse** · Disconnecting the pipe can close the client. Choose **随 ChatGPT 退出** to keep the connection until you quit ChatGPT. You can cancel this choice in the panel.

## Menu bar dashboard

<img src="docs/images/dashboard.png" width="360" alt="Dashboard showing quota windows, usage totals, a token chart and model shares with synthetic data">

Click the waveform to open or close the panel. Pin it to keep it visible and drag the header to move it. Press **Esc** to close it. The gear opens settings for login, appearance, individual composer icons and refresh intervals of 4 (default), 15, 30 or 60 seconds.

- **用量统计** · Choose today, the last 7 or 30 days, or all available history. Totals span accounts and include archived user conversations in the current macOS user's local Codex index. Subagents, remote-only logs and unreadable logs are excluded. Older logs without individual request records may contribute speed samples but no token totals. Hover over the chart for input, output and cached input. Expand **模型使用分布** for each model's share.
- **剩余额度** · Expand to see the trend for the recorded reset window. Check the source and time. **本机记录 · 账号未确认** can refer to a previous account. Forecasts require a fresh, attributed record and at least three samples spanning ten minutes with a net decline and no increase. The history selector does not change the quota window.
- **额度提醒** · Off by default. Enable menu bar highlighting and choose a threshold (default 20% remaining). macOS notifications require a separate switch and permission. Alerts require a connected conversation with both creator account and user IDs, a record less than 30 minutes old and a future reset. With the panel closed, background polling runs only for connected conversations with reminders enabled, at most once every 30 seconds.

## Read the indicators

| Hover over | What you can inspect |
| --- | --- |
| Context ring | Window usage, estimated text categories, remaining space, cached input and new input |
| Speedometer | Model, turns, requests, cumulative tokens, response speed, cache reuse and time to first token |
| Concentric circles | Recorded quota windows, remaining percentages, reset times and a usage pace marker |

Hold the pointer over an icon for about 200 ms. Move into the card to expand rows or inspect chart points. Move away or press **Esc** to close it. In narrow layouts, the first enabled icon opens tabs for the enabled cards. Token counts use K, where 1K equals 1,000 tokens.

The context card can show the recorded total while the reader estimates categories. Only this card asks for tokenization. The reader releases the tokenizer after 60 seconds without a detail request and keeps the counts for the current window.

The context card ranks categories by estimated tokens and numbers the top three. Expand **消息** to compare user and assistant text, or **工具调用** and **工具输出** to see the largest tool groups. Unrecognized tools and unmatched results count toward **未分类**.

**较上次** shows the change between consecutive recorded window totals with the same capacity. Compaction resets the comparison. The card shows the compaction count and the latest recorded time when available.

Hover over the blue line for generation time, output tokens and speed for one completed assistant message. The green line shows input tokens, reused tokens and the cache hit rate for one model request. Each series has its own timestamps and up to 14 samples.

The session card shows the latest measured request's hit rate and the session rate separately. The session rate divides total cached input by total input across requests with valid cache data. Expand **更多统计** for both totals. Quota snapshots can be stale or belong to an earlier account. See [metric definitions](docs/architecture.md#metrics) for the calculations.

## Privacy and trust

Codex Pulse starts ChatGPT with a Chrome DevTools Protocol pipe. This connection can control the client, so review the [host code](src/host) before running it. Codex Pulse opens no TCP debugging port, leaves the ChatGPT bundle intact and requires no Accessibility permission.

The reader processes local conversation logs, including message and tool text, to compute aggregates. It sends those aggregates to the in-app cards. Codex Pulse has no telemetry or external analytics service. ChatGPT retains its own network behavior. See [security notes](SECURITY.md).

## Remove or update

Disable launch at login, finish active tasks, quit ChatGPT and Codex Pulse, then move `~/Applications/Codex Pulse.app` to the Trash. To update, install the new app. To remove the local usage index, delete only `~/Library/Caches/io.github.ygzhu.codex-pulse/` while Codex Pulse is closed. A subsequent refresh rebuilds it from available logs. Leave `~/.codex` intact. See [security notes](SECURITY.md) for what the index stores.

[Help](docs/troubleshooting.md) · [Contributing](CONTRIBUTING.md) · [Changes](CHANGELOG.md) · [Third-party notices](THIRD_PARTY_NOTICES.md)

## Credits

The interaction design draws inspiration from [agy-powertools](https://github.com/WhiteBr1ck/agy-powertools) and [codex-context-used-meter](https://github.com/Minghou-Lei/codex-context-used-meter). The tool reads local records produced by [Codex](https://github.com/openai/codex). OpenAI does not maintain or endorse this project.
