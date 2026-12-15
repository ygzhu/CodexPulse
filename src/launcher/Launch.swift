import AppKit

@main
final class Launcher: NSObject, NSApplicationDelegate {
    private let service = Process()
    private var waitingForQuit = false
    private let bundleID = "com.openai.codex"

    static func main() {
        let delegate = Launcher()
        let app = NSApplication.shared
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    private var clients: [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if clients.isEmpty {
            launch()
            return
        }
        let dialog = NSAlert()
        dialog.messageText = "请先退出正在运行的 ChatGPT"
        dialog.informativeText = "输入框增强需要在启动时连接。选择等待后，请在任务完成时用 ⌘Q 退出 ChatGPT，PowerTools 会自动重新打开它。"
        dialog.addButton(withTitle: "等待退出")
        dialog.addButton(withTitle: "取消")
        NSApp.activate(ignoringOtherApps: true)
        guard dialog.runModal() == .alertFirstButtonReturn else {
            NSApp.terminate(nil)
            return
        }
        waitingForQuit = true
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(launchWhenReady),
            name: NSWorkspace.didTerminateApplicationNotification, object: nil
        )
        launchWhenReady()
    }

    @objc private func launchWhenReady() {
        guard waitingForQuit, clients.isEmpty else { return }
        waitingForQuit = false
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        launch()
    }

    private func launch() {
        service.executableURL = URL(fileURLWithPath: "/Applications/ChatGPT.app/Contents/Resources/node")
        service.arguments = [Bundle.main.resourceURL!.appendingPathComponent("host/start.mjs").path]
        service.terminationHandler = { process in
            DispatchQueue.main.async {
                if process.terminationStatus == 0 {
                    NSApp.terminate(nil)
                } else {
                    self.reportFailure("请确认 ChatGPT 已完全退出，并检查当前版本是否仍支持调试管道。")
                }
            }
        }
        do {
            try service.run()
        } catch {
            reportFailure(error.localizedDescription)
        }
    }

    private func reportFailure(_ reason: String) {
        let alert = NSAlert()
        alert.messageText = "Codex PowerTools 连接失败"
        alert.informativeText = reason
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
        NSApp.terminate(nil)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        clients.first?.activate()
        return true
    }
}
