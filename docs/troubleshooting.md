# Troubleshooting · 常见问题

For [remote Linux statistics](../README.md#remote-linux-hosts), install [v0.7.0](https://github.com/ygzhu/CodexPulse/releases/tag/v0.7.0) or later.

使用[远程 Linux 统计](../README.zh-CN.md#远程-linux-统计)需要安装 [v0.7.0](https://github.com/ygzhu/CodexPulse/releases/tag/v0.7.0) 或更高版本。

### Menu status · 菜单栏状态

**需要重新启动客户端** means the running instance has no connection to this launcher. Save your work before confirming a restart. **连接失败** can indicate a missing model button, a stopped statistics process or no UI response within 30 seconds. If the statistics process stops, choose **重新启动并启用增强…** after your tasks finish. Check the ChatGPT installation and version. You can keep using ChatGPT directly. When the client is closed, a failed launch also offers **打开原版 ChatGPT**.

「需要重新启动客户端」表示当前实例没有连接到本启动器。先保存工作再确认重启。「连接失败」可能是模型按钮位置发生变化、统计进程停止或 30 秒内未收到界面响应。如果统计进程停止，请等任务完成后选择「重新启动并启用增强…」。请检查客户端安装位置和版本。仍可直接使用 ChatGPT。若启动失败且客户端未运行，可以选择「打开原版 ChatGPT」。

If login startup needs approval, click the gear and follow the link to System Settings. If macOS rejects registration, keep the app in your Applications folder and open it manually.

登录启动需要批准时，点击齿轮，按提示在系统设置中批准登录项。若系统拒绝注册，请将应用放在应用程序文件夹中并手动打开。

### No icons · 没有图标

Check **输入框显示** under the gear. A narrow toolbar shows only the first enabled icon. Turning off the context icon restores the native ring. If needed, finish active tasks, quit ChatGPT with ⌘Q, then launch it through Codex Pulse and open a local Codex conversation. A client update can change the toolbar structure.

点击齿轮检查「输入框显示」。工具栏狭窄时只显示第一个启用的图标，关闭上下文图标会恢复原生圆环。如需重启，请等任务完成后按 ⌘Q 退出 ChatGPT，再从 Codex Pulse 启动并打开本地对话。升级后如果入口消失，请附上客户端版本和脱敏后的工具栏截图。

### Missing composer data · 输入框没有读数

Wait for a model response to finish. The composer needs an unarchived user conversation in the selected index. A subagent thread cannot supply it. A new chat can show the last local quota snapshot. An expired quota needs a fresh record.

请等模型完成一次回复。输入框需要对应机器上的未归档主会话，无法使用子智能体的记录。新聊天可以显示本机最近的额度记录，过期后需等待新记录。

**正在估算分类用量…** means the context card already has the recorded total and is waiting for a breakdown from the reader. Keep the pointer over the card to see the estimates. The reader releases its tokenizer after 60 seconds without detail requests and reloads it when needed.

「正在估算分类用量…」表示卡片已拿到实测总量，正在等待分类结果。将鼠标停在卡片上即可查看明细。连续 60 秒没有明细请求时，读取器会释放分词器，随后按需重新加载。

### SSH

**Missing host or missing SSH label.** Open ChatGPT through Codex Pulse, configure the SSH alias in Codex and refresh **偏好设置 → 远程机器**. The Mac needs a supported alias and a conversation-to-host mapping in the desktop index. A thread without a mapping follows the local lookup path. Until a conversation has an ID, the quota card may show **本机最近记录**.

**找不到机器或 SSH 标识。** 从 Codex Pulse 启动 ChatGPT，在 Codex 中配置 SSH 别名，再到「偏好设置 → 远程机器」刷新列表。Mac 需要从桌面端索引查到可用的别名和会话归属。缺少归属信息时只会查询本机。新聊天还没有会话 ID 时，额度卡片可能显示「本机最近记录」。

**Connection failed or identity changed.** Check that the alias works with the Mac’s system SSH client in noninteractive mode, without a reused connection. Confirm the destination, login and host key with a trusted administrator before reauthorizing. Do not bypass host key checks. Shell startup messages on standard output can interfere with the protocol. After fixing the connection, use **重试** on the card or **重新连接** in the panel.

**连接失败或身份变化。** 检查 Mac 系统 SSH 能否使用该别名免交互登录，且无需复用已有连接。重新授权前，请向可信管理员核实目标主机、登录用户和主机密钥，保留 SSH 主机密钥检查。非交互 Shell 启动时向标准输出打印欢迎语也会干扰协议。修复连接后，可在卡片中点「重试」或在面板中点「重新连接」。

**Offline or retired machine.** A refused connection can indicate a stopped SSH service or a changed port. A timeout can indicate a network problem. Neither confirms that a machine was deleted. Use **管理机器 → 测试连接** after checking the configuration. Temporarily disable the host to keep its grant, or forget it locally if it has been retired. If authentication fails, check your SSH login and key.

**离线或机器被回收。** 连接被拒绝时检查机器状态、端口与 SSH 服务。连接超时时检查网络。两种错误都无法单独证明机器被回收。修复后可在「管理机器」中点「测试连接」。暂时不用可以停用，确定不再使用可以在本机忘记。若提示认证失败，请检查 SSH 登录用户和密钥。

**Installation failed.** Check that Linux reports `x86_64` or `aarch64`, that the remote account can write and execute files in `~/.local/share/codex-pulse/bin/`, and that `sh` and GNU coreutils are available. The installer uses `uname`, `id`, `sha256sum`, `mkdir`, `mktemp`, `head -c`, `chmod`, `mv -T` and `rm`. The host needs no internet access, sudo, Python, Rust or separate SQLite installation. If automatic updates are off, use the single-host approval dialog to install a changed component.

**安装失败。** 检查 Linux 报告的架构是否为 `x86_64` 或 `aarch64`，远程账号能否在 `~/.local/share/codex-pulse/bin/` 中写入并执行程序，以及 `sh` 和上面列出的 GNU coreutils 命令能否使用。远端无需访问外网、使用 sudo 或另装 Python、Rust、SQLite。若关闭了自动更新，组件变化后可重新确认单机安装。

**Connected but missing data.** The SSH command must see the same `CODEX_HOME` as remote Codex, defaulting to `~/.codex`. Check that `state_5.sqlite` and its referenced logs are readable. The remote quota card requires that conversation’s own samples. Without a measured output token count, recent speed may be estimated from text and timing. Missing timing or text can leave the value blank. Remote usage dates follow the Linux time zone.

**已连接但缺少统计。** 请确认非交互 SSH 命令看到的 `CODEX_HOME` 与远程 Codex 一致，默认是 `~/.codex`。检查 `state_5.sqlite` 与其中记录的日志是否可读。远程额度只取自对应会话。没有实测输出 Token 数时，最近速度可按正文和生成时长估算。缺少时长或正文时可能显示「—」。远程统计按 Linux 主机的时区划分日期。

**Removal.** Revoke and uninstall while the original host is still configured and reachable. If the component remains, check the [file locations and removal rules](../SECURITY.md#remote-access) before manual cleanup. The history cache survives uninstall.

**卸载。** 请在原主机仍有配置且可以连接时选择「撤销并卸载」。如果远端程序仍在，手动清理前请核对[文件位置和移除条件](../SECURITY.md#remote-access)。卸载会清除 Mac 上的离线统计，保留远端历史缓存。

### Dashboard and alerts · 统计卡片与提醒

If you still see the old menu after upgrading, finish active tasks, quit ChatGPT and Codex Pulse, then open the newly installed Codex Pulse. If totals look low, expand the time range and check the skipped log count. Older logs can lack individual request records. If the cache is damaged, quit Codex Pulse and delete only `~/Library/Caches/io.github.ygzhu.codex-pulse/`, then reopen the panel.

如果升级后仍显示旧菜单，请等任务完成后退出 ChatGPT 和 Codex Pulse，再打开新安装的 Codex Pulse。统计偏低时可扩大时段，查看不可用日志数量。部分旧日志缺少逐次请求记录。若缓存损坏，请退出 Codex Pulse，仅删除 `~/Library/Caches/io.github.ygzhu.codex-pulse/`，再启动并打开卡片。

Refreshing reads logs on the selected machine. Forecasts need enough samples in the same reset cycle. Both forecasts and alerts require a connected conversation with known creator account and user IDs, a record less than 30 minutes old and a future reset. Check the reminder threshold, the separate macOS notification switch and System Settings. A notification already sent for the same owner, quota window and reset cycle will not repeat.

刷新会重读所选机器上的日志。预测需要同一周期内有足够的样本。预测和提醒都要求当前会话已连接，创建者的账号和用户标识齐全，采样距今不足 30 分钟且重置时间尚未到达。请检查提醒阈值、单独的 macOS 通知开关及系统通知权限。同一归属、同种额度在同一重置周期内最多通知一次。

### Build or launch fails · 构建或启动失败

Check that `/Applications/ChatGPT.app/Contents/MacOS/ChatGPT` exists. Check that the app contains `Contents/Resources/bin/pulse-core`. Build locally if macOS cannot verify a downloaded app.

检查 `/Applications/ChatGPT.app/Contents/MacOS/ChatGPT` 是否存在。检查应用包内是否有 `Contents/Resources/bin/pulse-core`。若 macOS 无法验证下载的应用，请从源码构建。

For v0.9.0, check Xcode Command Line Tools and the output of `rustup show`. On the Mac, run `./scripts/prepare.sh` with access to Rust distribution servers, the Cargo registry and ziglang.org. Resolve download or checksum failures before running `./scripts/check.sh`. The resulting app includes `Contents/Resources/bin/pulse-core` and its vocabulary. Python and the developer tools are no longer runtime dependencies.

构建 v0.9.0 时，请检查 Xcode 命令行工具和 `rustup show` 的输出。在 Mac 上运行 `./scripts/prepare.sh` 时需要访问 Rust 下载站、Cargo 仓库和 ziglang.org。解决下载或校验错误后，再运行 `./scripts/check.sh`。生成的应用内置 `Contents/Resources/bin/pulse-core` 和词表，运行时无需 Python 或开发工具。

## A machine or model is missing in Analytics

Hover over the excluded count to identify missing machines. Use the menu bar panel to resume or reconnect an approved host. If remote updates are disabled, approve the current reader before refreshing Analytics with ⌘R. A host can also be omitted if its index changes between pages. The menu bar may still show a dated offline summary. Analytics only combines live results. The first read after upgrading can take longer while each machine rebuilds its own index.

Missing speed or latency means the log did not provide a usable sample for that model. The dashboard uses each host’s time zone, while Analytics uses the Mac’s time zone across all sources. This can shift records between days.
