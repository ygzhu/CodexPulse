# <img src="docs/images/pulse.png" width="40" align="center" alt=""> Codex Pulse

[English](README.md) · [三张卡片总览](docs/images/preview.png) · [工作原理](docs/architecture.md) · [MIT 许可证](LICENSE)

将鼠标停在模型选择器左侧，就能看到当前对话还剩多少上下文、回复生成速度和额度重置时间。Codex Pulse 是一款独立开发的 macOS 启动器，适用于 ChatGPT 桌面端中的 Codex。当前界面为简体中文。

![鼠标依次悬停在输入框的三个图标上，查看上下文用量、速度与缓存曲线和账号额度](docs/images/hover.gif)

*这段 16 秒的演示使用模拟数据，展示菜单栏操作、展开工具输出明细以及查看速度和额度的过程。[查看原尺寸动图](docs/images/hover.gif)*

## 安装与启动

需要 Apple Silicon、macOS 14 或更高版本、Xcode 命令行工具，以及安装在 `/Applications/ChatGPT.app` 的兼容客户端。在 macOS 15.5 上使用 ChatGPT 26.1209.41427 和 26.1212.21740 的独立配置测试了启动与连接。桌面端升级可能改变界面结构和本地日志格式。

### 下载已发布的 Apple Silicon 版本

从 [v0.3.0 发布页](https://github.com/ygzhu/CodexPulse/releases/tag/v0.3.0) 下载应用 ZIP 和对应的 `.sha256` 文件。在下载目录运行 `shasum -a 256 -c Codex-Pulse-v0.3.0-arm64.zip.sha256`，确认显示 `OK`。解压后将 **Codex Pulse.app** 移到 `~/Applications` 并打开。此版本使用临时签名，未经 Apple 公证。如果 macOS 阻止打开，请按下方步骤从源码构建。

### 从源码构建

在 GitHub 上选择 **Code → Download ZIP** 下载并解压源码，或克隆本仓库。进入项目根目录后运行下面的命令。

```sh
./scripts/prepare.sh
./scripts/check.sh
./scripts/install.sh
open "$HOME/Applications/Codex Pulse.app"
```

准备脚本下载两个 Python 依赖和分词词表。检查脚本构建应用、进行本地临时签名并运行测试。安装脚本把应用放入当前用户的「应用程序」文件夹，已有同名应用时会停止。

### 启动 Codex Pulse

手动打开 **Codex Pulse** 时，如果 ChatGPT 未运行，启动器会带着增强功能打开它。点击菜单栏的心电图标查看状态。

- **客户端未运行**　点击「启动 ChatGPT 并启用增强」。手动退出 ChatGPT 后，菜单栏仍会保留，客户端不会自动重开。
- **需要重新启动客户端**　直接打开 ChatGPT 或更新后自动重启会产生独立进程。等任务完成后选择「重新启动并启用增强…」，确认后才会请求正常退出。选「稍后」可保持原状。若已在客户端取消退出，请在菜单中点「取消重启」。等待超过 15 秒后本次重启失效。
- **等待本地会话**　请打开有本地用量记录的 Codex 对话。输入框图标可见且成功读取当前会话数据后，状态才会变为「已连接」。刷新同一进程中的页面会重新加载图标。
- **登录时启动 Codex Pulse**　默认关闭。开启后，登录 Mac 时只启动菜单栏工具。若开关显示短横线，可从菜单进入系统设置批准登录项。
- **退出 Codex Pulse**　有连接时，直接断开管道可能导致客户端退出。选择「随 ChatGPT 退出」会等待你正常退出客户端，等待期间可在菜单中取消。

## 使用

| 入口 | 可以查看的内容 |
| --- | --- |
| 上下文圆环 | 窗口用量、文本分类估算、剩余空间、缓存复用和新增输入 |
| 仪表盘 | 实际模型、轮次、请求数、累计 Token、速度与缓存趋势、首 Token 延迟 |
| 同心圆 | 日志中记录的额度周期、剩余比例、重置时间和匀速使用参考线 |

悬停约 200 毫秒展开，移进卡片可查看分类详情和曲线采样点。移开鼠标或按 **Esc** 收起。工具栏空间不足时，悬停圆环即可在卡片顶部切换三个标签。上下文和会话卡片里的 Token 数量统一用 K 表示，1K 等于 1,000 Token。

- 上下文总量来自日志。分类按可见文本估算，按占用量从大到小排列，前三项标有序号。占比以窗口上限为分母。图片、压缩和工具输出截断会造成差异。
- 点击「消息」可对比用户消息和助手回复。展开「工具调用」或「工具输出」可查看占用最大的三个工具分组，其余合并显示。无法识别的工具和无法匹配调用的输出计入「未分类」。
- 「较上次」显示相邻两次同容量记录的 Token 净变化。首次记录、容量变化或压缩后首次记录显示「—」。发生压缩时会显示累计次数，有时间记录时还会显示最近一次压缩时间。
- 速度按已经完成的助手消息正文统计，排除生成时长不足 250 毫秒的样本。平均速度按时长加权，峰值取单条消息的最高均速。缓存命中率为缓存复用的输入 Token 占输入总数的比例。
- 额度来自本会话最近一次可用记录。新聊天显示本机最近记录。切换账号后可能仍会看到旧账号数据，请留意采样时间。刷新按钮仅重读本地日志。

## 隐私与权限

启动器通过 Chrome DevTools Protocol 管道连接 ChatGPT。这条管道具备控制客户端的能力，运行前请确认你信任[相关代码](src/host)。工具不开放 TCP 调试端口，不修改官方安装包，也不需要 macOS 辅助功能权限。

读取器在本机处理会话日志中的消息和工具文本，将汇总指标传给输入框组件。Codex Pulse 不收集遥测数据，不向外部服务上传会话。ChatGPT 自身的联网行为保持不变。详见[安全说明](SECURITY.md)。

## 更新与卸载

先关闭「登录时启动 Codex Pulse」，等任务结束后退出 ChatGPT 和 Codex Pulse，再将 `~/Applications/Codex Pulse.app` 移至废纸篓即可卸载。需要更新时，从新版源码目录重新构建安装。卸载不影响会话记录。

[常见问题](docs/troubleshooting.md) · [参与贡献](CONTRIBUTING.md) · [版本记录](CHANGELOG.md) · [第三方许可](THIRD_PARTY_NOTICES.md)

## 致谢

交互设计参考了 [agy-powertools](https://github.com/WhiteBr1ck/agy-powertools) 和 [codex-context-used-meter](https://github.com/Minghou-Lei/codex-context-used-meter)。本工具读取 [Codex](https://github.com/openai/codex) 生成的本地记录，由社区独立开发，与 OpenAI 无隶属关系。
