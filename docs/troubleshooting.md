# Troubleshooting · 常见问题

### No icons · 没有图标

Finish active tasks and quit ChatGPT with ⌘Q. Open Codex PowerTools, then open a local Codex chat with the model selector visible. Check for a single ring in narrow layouts. An application update can change the toolbar structure.

请等任务完成后按 ⌘Q 退出 ChatGPT，再从 Codex PowerTools 启动。进入有模型选择器的本地 Codex 对话。空间不足时只显示一个圆环。升级后如果入口消失，请附上客户端版本和脱敏后的工具栏截图。

### No data · 没有读数

Wait for a model response to finish. Archived threads, subagents and conversations stored only on remote hosts lack a matching active local main thread. A new chat can show the last local quota snapshot. An expired quota needs a fresh record.

请等模型完成一次回复。归档会话、子任务和仅保存在远端的对话可能没有对应的本地主会话。新聊天可以显示本机最近的额度记录，过期后需等待新记录。

### Build or launch fails · 构建或启动失败

Run `xcode-select -p` to check the developer tools installation. If missing, install Command Line Tools with `xcode-select --install`. Check that `/Applications/ChatGPT.app/Contents/Resources/node` exists. Re-run `./scripts/prepare.sh` if a wheel or the vocabulary is missing. Build locally if macOS cannot verify a downloaded app.

运行 `xcode-select -p` 检查命令行开发工具。缺少时可运行 `xcode-select --install`。检查 ChatGPT 是否安装在「应用程序」中且自带 Node。分词组件或词表缺失时重新运行 `./scripts/prepare.sh`。若 macOS 无法验证下载的应用，请从源码构建。
