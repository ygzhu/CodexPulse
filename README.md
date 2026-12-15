# <img src="docs/images/pulse.png" width="40" align="center" alt=""> Codex Pulse

[简体中文](README.zh-CN.md) · [All three cards](docs/images/preview.png) · [How it works](docs/architecture.md) · [MIT](LICENSE)

Hover over the icons beside the model picker to see how much context is left, how fast replies arrive, and when your quota resets. Codex Pulse is an independent macOS launcher for the Codex experience in ChatGPT. The current interface is in Simplified Chinese.

![Hovering over the composer icons reveals context usage, speed and cache trends, and quota reset times](docs/images/hover.gif)

*This 16-second demo uses synthetic data to show the menu bar, tool output breakdown, speed and cache samples, and quota windows. [View full size](docs/images/hover.gif).*

## Try it

**Compatibility** · Apple Silicon, macOS 14 or later, Xcode Command Line Tools, and a compatible ChatGPT installation at `/Applications/ChatGPT.app`. Launch and connection tests used isolated profiles on macOS 15.5 with ChatGPT 26.1209.41427 and 26.1212.21740. The app relies on private UI structure and local log formats that can change with desktop updates.

### Download for Apple Silicon

The speed and cache details shown above are available in the v0.4.0 source build. The v0.3.0 download includes the previous session card.

Download the app ZIP and its `.sha256` file from [v0.3.0](https://github.com/ygzhu/CodexPulse/releases/tag/v0.3.0). In the download directory, run `shasum -a 256 -c Codex-Pulse-v0.3.0-arm64.zip.sha256` and check for `OK`. Unzip the app, move **Codex Pulse.app** to `~/Applications` and open it. The build uses an ad hoc signature and has no Apple notarization. If macOS blocks it, follow the source build instructions below.

### Build from source

Get the source via **Code → Download ZIP** or clone this repository. Extract it and run these commands from the project root.

```sh
./scripts/prepare.sh
./scripts/check.sh
./scripts/install.sh
open "$HOME/Applications/Codex Pulse.app"
```

The first command downloads two Python packages and the tokenizer vocabulary. The second runs checks and builds an ad hoc signed app. Installation targets your own Applications folder and refuses to replace an existing copy.

### Launch Codex Pulse

Opening **Codex Pulse** manually starts ChatGPT with the indicators if the client is closed. Click the waveform in the menu bar for connection status and actions.

- **客户端未运行** · Choose **启动 ChatGPT 并启用增强** to open the client. Quitting ChatGPT leaves the menu available without reopening the client.
- **需要重新启动客户端** · An independent launch or an update that starts a new process needs a restart. Finish your work, choose **重新启动并启用增强…** and confirm a normal quit. Select **稍后** to defer. If you cancel the quit in ChatGPT, choose **取消重启** in the menu. The request expires after 15 seconds.
- **等待本地会话** · Open a local Codex conversation. **已连接** appears once the controls are visible and the active conversation has returned data. Reloading a page in the same process reinstalls the indicators.
- **登录时启动 Codex Pulse** · Off by default. When enabled, only the menu bar app starts at login. A dash means macOS requires approval in System Settings.
- **退出 Codex Pulse** · Disconnecting the pipe can close the client. Choose **随 ChatGPT 退出** to keep the connection until you quit ChatGPT. You can cancel this choice in the menu.

## Read the indicators

| Hover over | What you can inspect |
| --- | --- |
| Context ring | Window usage, estimated text categories, remaining space, cached input and new input |
| Speedometer | Model, turns, requests, cumulative tokens, response speed, cache reuse and time to first token |
| Concentric circles | Recorded quota windows, remaining percentages, reset times and a usage pace marker |

Hold the pointer over an icon for about 200 ms. Move into the card to expand rows or inspect chart points. Move away or press **Esc** to close it. In narrow layouts, the ring opens a card with three tabs. The context and session cards display token counts in K, where 1K equals 1,000 tokens.

The context card ranks categories by estimated tokens and numbers the top three. Expand **消息** to compare user and assistant text, or **工具调用** and **工具输出** to see the largest tool groups. Unrecognized tools and unmatched results count toward **未分类**.

**较上次** shows the change between consecutive recorded window totals with the same capacity. Compaction resets the comparison. The card shows the compaction count and the latest recorded time when available.

Hover over the blue line for generation time, output tokens and speed for one completed assistant message. The green line shows input tokens, reused tokens and the cache hit rate for one model request. Each series has its own timestamps and up to 14 samples.

The session card shows the latest measured request's hit rate and the session rate separately. The session rate divides total cached input by total input across requests with valid cache data. Expand **更多统计** for both totals. Quota snapshots can be stale or belong to an earlier account. See [metric definitions](docs/architecture.md#metrics) for the calculations.

## Privacy and trust

Codex Pulse starts ChatGPT with a Chrome DevTools Protocol pipe. This connection can control the client, so review the [host code](src/host) before running it. Codex Pulse opens no TCP debugging port, leaves the ChatGPT bundle intact and requires no Accessibility permission.

The reader processes local conversation logs, including message and tool text, to compute aggregates. It sends those aggregates to the in-app cards. Codex Pulse has no telemetry or external analytics service. ChatGPT retains its own network behavior. See [security notes](SECURITY.md).

## Remove or update

Disable launch at login, finish active tasks, quit ChatGPT and Codex Pulse, then move `~/Applications/Codex Pulse.app` to the Trash. To update, build and install again from a fresh source directory. Your conversations stay in place.

[Help](docs/troubleshooting.md) · [Contributing](CONTRIBUTING.md) · [Changes](CHANGELOG.md) · [Third-party notices](THIRD_PARTY_NOTICES.md)

## Credits

The interaction design draws inspiration from [agy-powertools](https://github.com/WhiteBr1ck/agy-powertools) and [codex-context-used-meter](https://github.com/Minghou-Lei/codex-context-used-meter). The tool reads local records produced by [Codex](https://github.com/openai/codex). OpenAI does not maintain or endorse this project.
