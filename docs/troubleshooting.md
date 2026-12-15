# Troubleshooting · 常见问题

### Menu status · 菜单栏状态

**需要重新启动客户端** means the running instance has no connection to this launcher. Save your work before confirming a restart. **连接失败** can indicate a missing model button, a stopped statistics process or no UI response within 30 seconds. If the statistics process stops, choose **重新启动并启用增强…** after your tasks finish. Check the ChatGPT installation and version. You can keep using ChatGPT directly. When the client is closed, a failed launch also offers **打开原版 ChatGPT**.

「需要重新启动客户端」表示当前实例没有连接到本启动器。先保存工作再确认重启。「连接失败」可能是模型按钮位置发生变化、统计进程停止或 30 秒内未收到界面响应。如果统计进程停止，请等任务完成后选择「重新启动并启用增强…」。请检查客户端安装位置和版本。仍可直接使用 ChatGPT。若启动失败且客户端未运行，可以选择「打开原版 ChatGPT」。

If login startup needs approval, click the gear and follow the link to System Settings. If macOS rejects registration, keep the app in your Applications folder and open it manually.

登录启动需要批准时，点击齿轮，按提示在系统设置中批准登录项。若系统拒绝注册，请将应用放在应用程序文件夹中并手动打开。

### No icons · 没有图标

Check **输入框显示** under the gear. A narrow toolbar shows only the first enabled icon. Turning off the context icon restores the native ring. If needed, finish active tasks, quit ChatGPT with ⌘Q, then launch it through Codex Pulse and open a local Codex conversation. A client update can change the toolbar structure.

点击齿轮检查「输入框显示」。工具栏狭窄时只显示第一个启用的图标，关闭上下文图标会恢复原生圆环。如需重启，请等任务完成后按 ⌘Q 退出 ChatGPT，再从 Codex Pulse 启动并打开本地对话。升级后如果入口消失，请附上客户端版本和脱敏后的工具栏截图。

### Missing composer data · 输入框没有读数

Wait for a model response to finish. Archived threads, subagents and conversations stored only on remote hosts lack a matching active local main thread. A new chat can show the last local quota snapshot. An expired quota needs a fresh record.

请等模型完成一次回复。归档会话、子任务和仅保存在远端的对话可能没有对应的本地主会话。新聊天可以显示本机最近的额度记录，过期后需等待新记录。

**正在估算分类用量…** means the context card already has the recorded total and is waiting for a local breakdown. Keep the pointer over the card to see the estimates. The reader releases its tokenizer after 60 seconds without detail requests and reloads it when needed.

「正在估算分类用量…」表示卡片已拿到实测总量，正在等待本机分类结果。将鼠标停在卡片上即可查看明细。连续 60 秒没有明细请求时，读取器会释放分词器，随后按需重新加载。

### Dashboard and alerts · 统计卡片与提醒

If you still see the old menu after upgrading, finish active tasks, quit ChatGPT and Codex Pulse, then open the newly installed Codex Pulse. If totals look low, expand the time range and check the skipped log count. Older logs can lack individual request records. If the cache is damaged, quit Codex Pulse and delete only `~/Library/Caches/io.github.ygzhu.codex-pulse/`, then reopen the panel.

如果升级后仍显示旧菜单，请等任务完成后退出 ChatGPT 和 Codex Pulse，再打开新安装的 Codex Pulse。统计偏低时可扩大时段，查看不可用日志数量。部分旧日志缺少逐次请求记录。若缓存损坏，请退出 Codex Pulse，仅删除 `~/Library/Caches/io.github.ygzhu.codex-pulse/`，再启动并打开卡片。

Refreshing reads local logs. Forecasts need enough samples in the same reset cycle. Both forecasts and alerts require a connected conversation with known creator account and user IDs, a record less than 30 minutes old and a future reset. Check the reminder threshold, the separate macOS notification switch and System Settings. A notification already sent for the same owner, quota window and reset cycle will not repeat.

刷新只会重读本机日志。预测需要同一周期内有足够的样本。预测和提醒都要求当前会话已连接，创建者的账号和用户标识齐全，采样距今不足 30 分钟且重置时间尚未到达。请检查提醒阈值、单独的 macOS 通知开关及系统通知权限。同一归属、同种额度在同一重置周期内最多通知一次。

### Build or launch fails · 构建或启动失败

Check that `/Applications/ChatGPT.app/Contents/Resources/node` exists. Check that the app contains `Contents/Resources/bin/pulse-core`. Build locally if macOS cannot verify a downloaded app.

检查 `/Applications/ChatGPT.app/Contents/Resources/node` 是否存在。检查应用包内是否有 `Contents/Resources/bin/pulse-core`。若 macOS 无法验证下载的应用，请从源码构建。

To build v0.6.0 from source, check the developer tools and run `rustc --version` and `cargo --version` to confirm that stable Rust is on your PATH. Fetch the locked dependencies with `./scripts/prepare.sh` and rebuild with `./scripts/check.sh`. The resulting app includes `Contents/Resources/bin/pulse-core` and its vocabulary. Python and the developer tools are no longer runtime dependencies.

从源码构建 v0.6.0 时，请检查命令行工具，并运行 `rustc --version` 和 `cargo --version` 确认 PATH 中可找到 Rust 稳定版。运行 `./scripts/prepare.sh` 下载锁定版本的依赖，再运行 `./scripts/check.sh` 重新构建。生成的应用内置 `Contents/Resources/bin/pulse-core` 和词表，运行时无需 Python 或开发工具。
