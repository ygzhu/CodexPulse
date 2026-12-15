# <img src="docs/images/pulse.png" width="40" align="center" alt=""> Codex Pulse

[English](README.md) · [三张卡片总览](docs/images/preview.png) · [工作原理](docs/architecture.md) · [MIT 许可证](LICENSE)

将鼠标停在模型选择器左侧，就能看到当前对话还剩多少上下文、回复生成速度和额度重置时间。Codex Pulse 是一款独立开发的 macOS 启动器，适用于 ChatGPT 桌面端中的 Codex。当前界面为简体中文。

![鼠标依次悬停在输入框的三个图标上，查看上下文用量、速度与缓存曲线和账号额度](docs/images/hover.gif)

*这段 9 秒演示使用模拟数据。[查看原尺寸动图](docs/images/hover.gif)*

## 安装与启动

需要 Apple Silicon、macOS 14 或更高版本、Xcode 命令行工具，以及安装在 `/Applications/ChatGPT.app` 的兼容客户端。集成功能在 macOS 15.5 和 ChatGPT 26.1209.41427 上验证过。桌面端升级可能改变界面结构和本地日志格式。

### 下载 Apple Silicon 版本

从 [v0.1.0 发布页](https://github.com/ygzhu/CodexPulse/releases/tag/v0.1.0) 下载应用 ZIP 和对应的 `.sha256` 文件。在下载目录运行 `shasum -a 256 -c Codex-Pulse-v0.1.0-arm64.zip.sha256`，确认显示 `OK`。解压后将 **Codex Pulse.app** 移到 `~/Applications` 并打开。此版本使用临时签名，未经 Apple 公证。如果 macOS 阻止打开，请按下方步骤从源码构建。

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

如果 ChatGPT 正在运行，请选 **等待退出**。等手头任务结束，再在 ChatGPT 中按 **⌘Q** 完全退出。启动器会重新打开客户端。以后使用增强功能时打开 **Codex Pulse**，直接启动 ChatGPT 即可使用原版界面。

## 使用

| 入口 | 可以查看的内容 |
| --- | --- |
| 上下文圆环 | 窗口用量、文本分类估算、剩余空间、缓存复用和新增输入 |
| 仪表盘 | 实际模型、轮次、请求数、累计 Token、速度与缓存趋势、首 Token 延迟 |
| 同心圆 | 日志中记录的额度周期、剩余比例、重置时间和匀速使用参考线 |

悬停约 200 毫秒展开，移进卡片可查看分类详情和曲线采样点。移开鼠标或按 **Esc** 收起。工具栏空间不足时，悬停圆环即可在卡片顶部切换三个标签。

- 上下文总量来自日志。分类按可见文本估算，每项占比以窗口上限为分母。图片、压缩和工具输出截断会造成差异。
- 速度按已经完成的助手消息正文统计，排除生成时长不足 250 毫秒的样本。平均速度按时长加权，峰值取单条消息的最高均速。缓存命中率为缓存复用的输入 Token 占输入总数的比例。
- 额度来自本会话最近一次可用记录。新聊天显示本机最近记录。切换账号后可能仍会看到旧账号数据，请留意采样时间。刷新按钮仅重读本地日志。

## 隐私与权限

启动器通过 Chrome DevTools Protocol 管道连接 ChatGPT。这条管道具备控制客户端的能力，运行前请确认你信任[相关代码](src/host)。工具不开放 TCP 调试端口，不修改官方安装包，也不需要 macOS 辅助功能权限。

读取器在本机处理会话日志中的消息和工具文本，将汇总指标传给输入框组件。Codex Pulse 不收集遥测数据，不向外部服务上传会话。ChatGPT 自身的联网行为保持不变。详见[安全说明](SECURITY.md)。

## 更新与卸载

退出 ChatGPT 后，将 `~/Applications/Codex Pulse.app` 移至废纸篓即可卸载。需要更新时，从新版源码目录重新构建安装。卸载不影响会话记录。

[常见问题](docs/troubleshooting.md) · [参与贡献](CONTRIBUTING.md) · [版本记录](CHANGELOG.md) · [v0.2.0 待办](TODO.md) · [第三方许可](THIRD_PARTY_NOTICES.md)

## 致谢

交互设计参考了 [agy-powertools](https://github.com/WhiteBr1ck/agy-powertools) 和 [codex-context-used-meter](https://github.com/Minghou-Lei/codex-context-used-meter)。本工具读取 [Codex](https://github.com/openai/codex) 生成的本地记录，由社区独立开发，与 OpenAI 无隶属关系。
