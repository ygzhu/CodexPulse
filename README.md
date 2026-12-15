# <img src="docs/images/pulse.png" width="40" align="center" alt=""> Codex Pulse

[简体中文](README.zh-CN.md) · [All three cards](docs/images/preview.png) · [How it works](docs/architecture.md) · [MIT](LICENSE)

Hover over the icons beside the model picker to see how much context is left, how fast replies arrive, and when your quota resets. Codex Pulse is an independent macOS launcher for the Codex experience in ChatGPT. The current interface is in Simplified Chinese.

![Hovering over the composer icons reveals context usage, speed and cache trends, and quota reset times](docs/images/hover.gif)

*This 9-second demo uses synthetic data. [View full size](docs/images/hover.gif).*

## Try it

**Compatibility** · Apple Silicon, macOS 14 or later, Xcode Command Line Tools, and a compatible ChatGPT installation at `/Applications/ChatGPT.app`. The integration was tested on macOS 15.5 with ChatGPT 26.1209.41427. The app relies on private UI structure and local log formats that can change with desktop updates.

### Download for Apple Silicon

Download the app ZIP and its `.sha256` file from [v0.1.0](https://github.com/ygzhu/CodexPulse/releases/tag/v0.1.0). In the download directory, run `shasum -a 256 -c Codex-Pulse-v0.1.0-arm64.zip.sha256` and check for `OK`. Unzip the app, move **Codex Pulse.app** to `~/Applications` and open it. The build uses an ad hoc signature and has no Apple notarization. If macOS blocks it, follow the source build instructions below.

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

If ChatGPT is already open, select **等待退出** (wait for quit). Finish any running tasks and press **⌘Q** in ChatGPT. The launcher reopens it with the indicators enabled. For subsequent sessions, open **Codex Pulse**. Launching ChatGPT directly starts the standard interface.

## Read the indicators

| Hover over | What you can inspect |
| --- | --- |
| Context ring | Window usage, estimated text categories, remaining space, cached input and new input |
| Speedometer | Model, turns, requests, cumulative tokens, response speed, cache reuse and time to first token |
| Concentric circles | Recorded quota windows, remaining percentages, reset times and a usage pace marker |

Hold the pointer over an icon for about 200 ms. Move into the card to expand rows or inspect chart points. Move away or press **Esc** to close it. In narrow layouts, the ring opens a card with three tabs.

The context total comes from the local usage record. Category estimates can differ from it. Speeds describe completed assistant messages. Quota snapshots can be stale or belong to an earlier account. See [metric definitions](docs/architecture.md#metrics) for the exact calculations.

## Privacy and trust

Codex Pulse starts ChatGPT with a Chrome DevTools Protocol pipe. This connection can control the client, so review the [host code](src/host) before running it. Codex Pulse opens no TCP debugging port, leaves the ChatGPT bundle intact and requires no Accessibility permission.

The reader processes local conversation logs, including message and tool text, to compute aggregates. It sends those aggregates to the in-app cards. Codex Pulse has no telemetry or external analytics service. ChatGPT retains its own network behavior. See [security notes](SECURITY.md).

## Remove or update

Quit ChatGPT and move `~/Applications/Codex Pulse.app` to the Trash. To update, build and install again from a fresh source directory. Your conversations stay in place.

[Help](docs/troubleshooting.md) · [Contributing](CONTRIBUTING.md) · [Changes](CHANGELOG.md) · [v0.2.0 roadmap (中文)](TODO.md) · [Third-party notices](THIRD_PARTY_NOTICES.md)

## Credits

The interaction design draws inspiration from [agy-powertools](https://github.com/WhiteBr1ck/agy-powertools) and [codex-context-used-meter](https://github.com/Minghou-Lei/codex-context-used-meter). The tool reads local records produced by [Codex](https://github.com/openai/codex). OpenAI does not maintain or endorse this project.
