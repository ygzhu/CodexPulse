import AppKit
import ServiceManagement

@main
@MainActor
final class Launcher: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let bundleID = "com.openai.codex"
    private let appURL = URL(fileURLWithPath: "/Applications/ChatGPT.app")
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let menu = NSMenu()
    private let runningApplications: (String) -> [NSRunningApplication]
    private let status = NSMenuItem()
    private let detail = NSMenuItem()
    private let primary = NSMenuItem()
    private let restart = NSMenuItem()
    private let standard = NSMenuItem()
    private let login = NSMenuItem()
    private let settings = NSMenuItem()
    private let quit = NSMenuItem()
    private var session: HostSession?
    private var launchFailure: String?
    private var restarting: NSRunningApplication?
    private var restartTimer: Timer?
    private var quitWithClient = false
    private let quitTimeout: TimeInterval = 15

    init(runningApplications: @escaping (String) -> [NSRunningApplication]) {
        self.runningApplications = runningApplications
        super.init()
    }

    static func main() {
        let app = NSApplication.shared
        let delegate = Launcher(runningApplications: NSRunningApplication.runningApplications(withBundleIdentifier:))
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    private var clients: [NSRunningApplication] {
        runningApplications(bundleID).filter { !$0.isTerminated }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let event = NSAppleEventManager.shared().currentAppleEvent
        let launchReason = event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue
        let loginLaunch = event?.eventID == kAEOpenApplication && launchReason == keyAELaunchedAsLogInItem
        configureMenu()
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            center.addObserver(self, selector: #selector(clientChanged), name: name, object: nil)
        }
        center.addObserver(self, selector: #selector(cancelRestart), name: NSWorkspace.willPowerOffNotification, object: nil)
        updateLoginItem()
        updateMenu()
        if !loginLaunch && clients.isEmpty { startEnhancedClient() }
    }

    private func configureMenu() {
        menu.autoenablesItems = false
        menu.delegate = self
        statusItem.menu = menu
        statusItem.button?.image = NSImage(systemSymbolName: "waveform.path.ecg", accessibilityDescription: "Codex Pulse")
        let title = menu.addItem(withTitle: "Codex Pulse", action: nil, keyEquivalent: "")
        title.isEnabled = false
        status.isEnabled = false
        detail.isEnabled = false
        menu.addItem(status)
        menu.addItem(detail)
        menu.addItem(.separator())
        func add(_ item: NSMenuItem, title: String, action: Selector) {
            item.target = self
            item.title = title
            item.action = action
            menu.addItem(item)
        }
        add(primary, title: "启动 ChatGPT 并启用增强", action: #selector(openClient))
        add(restart, title: "重新启动并启用增强…", action: #selector(requestRestart))
        add(standard, title: "打开原版 ChatGPT", action: #selector(openChatGPT))
        menu.addItem(.separator())
        add(login, title: "登录时启动 Codex Pulse", action: #selector(toggleLogin))
        add(settings, title: "在系统设置中管理登录项…", action: #selector(openLoginSettings))
        menu.addItem(.separator())
        add(quit, title: "退出 Codex Pulse", action: #selector(requestQuit))
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        updateLoginItem()
        updateMenu()
    }

    private func updateMenu() {
        let running = clients
        let connectedClient = running.first { $0.processIdentifier == session?.clientPID }
        let canRestart = running.count == 1 && running.first?.bundleURL == appURL
        let failure = session?.failure ?? launchFailure
        var note: String?
        var color = NSColor.systemOrange
        if restarting != nil {
            status.title = "正在等待 ChatGPT 退出"
            note = "如果已取消退出，请取消本次重启。"
        } else if let failure {
            status.title = "连接失败"
            color = .systemRed
            note = failure
        } else if let session {
            switch session.state {
            case .started:
                status.title = "正在连接"
            case .waiting:
                status.title = "等待本地会话"
                note = "请打开本地对话。若仍无图标，请检查版本兼容性。"
            case .reading:
                status.title = "正在读取会话数据"
            case .connected:
                status.title = "已连接"
                color = .systemGreen
            case .unavailable:
                status.title = "会话数据不可用"
                note = "请悬停查看原因，或切换本地对话。"
            case .missingControls, .failed, .disconnected:
                status.title = "连接失败"
            }
        } else if running.isEmpty {
            status.title = "客户端未运行"
            color = .secondaryLabelColor
        } else {
            status.title = "需要重新启动客户端"
            if !canRestart { note = "请手动退出所有 ChatGPT 实例后再启动。" }
        }

        if quitWithClient { note = "ChatGPT 退出后，Codex Pulse 也将退出。" }
        status.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(paletteColors: [color]))
        statusItem.button?.toolTip = "Codex Pulse · " + status.title
        detail.title = note ?? ""
        detail.isHidden = note == nil
        primary.title = running.isEmpty ? "启动 ChatGPT 并启用增强" : "显示 ChatGPT"
        primary.isEnabled = !running.isEmpty || session == nil
        primary.isHidden = restarting != nil
        restart.title = restarting == nil ? "重新启动并启用增强…" : "取消重启"
        let needsRestart = session == nil || (failure != nil && connectedClient != nil)
        restart.isHidden = restarting == nil && !(canRestart && needsRestart)
        standard.isHidden = failure == nil || session != nil || !running.isEmpty
        quit.title = quitWithClient ? "取消随 ChatGPT 退出" : "退出 Codex Pulse"
    }

    private func updateLoginItem() {
        let loginStatus = SMAppService.mainApp.status
        login.state = loginStatus == .enabled ? .on : .off
        settings.isHidden = loginStatus != .requiresApproval
        if loginStatus == .requiresApproval { login.state = .mixed }
    }

    @objc private func clientChanged(_ notification: Notification) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              app.bundleIdentifier == bundleID else { return }
        launchFailure = nil
        if let restarting {
            if notification.name == NSWorkspace.didLaunchApplicationNotification && app != restarting {
                cancelRestart()
            } else if app == restarting && notification.name == NSWorkspace.didTerminateApplicationNotification {
                finishRestartIfReady()
            }
        }
        updateMenu()
    }

    @objc private func openClient() {
        let running = clients
        if running.isEmpty {
            startEnhancedClient()
        } else if running.count == 1 && running.first?.bundleURL == appURL {
            // A plain activate() leaves a windowless Electron client in the background.
            openChatGPT()
        } else {
            let managed = running.first { $0.processIdentifier == session?.clientPID }
            (managed ?? running.first)?.activate()
        }
    }

    private func startEnhancedClient() {
        guard session == nil, restarting == nil, clients.isEmpty else { return }
        launchFailure = nil
        let host = HostSession()
        session = host
        do {
            try host.start(onChange: { [weak self] in self?.updateMenu() }, onExit: { [weak self] code in
                self?.hostExited(code)
            })
        } catch {
            session = nil
            launchFailure = "请检查 /Applications/ChatGPT.app 和内置 Node 是否可用。"
        }
        updateMenu()
    }

    private func hostExited(_ code: Int32) {
        session = nil
        if quitWithClient {
            NSApp.terminate(nil)
            return
        }
        if code != 0 { launchFailure = "连接进程已退出，请检查安装和兼容性。" }
        finishRestartIfReady()
        updateMenu()
    }

    @objc private func requestRestart() {
        if restarting != nil {
            cancelRestart()
            return
        }
        let running = clients
        guard running.count == 1, let client = running.first, client.bundleURL == appURL else { return }
        let alert = NSAlert()
        alert.messageText = "重新启动 ChatGPT 并启用增强？"
        alert.informativeText = "退出会中断正在进行的任务。请先保存工作，等任务完成后再继续。Codex Pulse 只会请求正常退出。"
        alert.addButton(withTitle: "稍后")
        alert.addButton(withTitle: "重新启动")
        NSApp.activate()
        guard alert.runModal() == .alertSecondButtonReturn, clients == [client] else { return }
        quitWithClient = false
        restarting = client
        guard client.terminate() else {
            cancelRestart()
            launchFailure = "无法请求退出。请在 ChatGPT 内按 ⌘Q 后再启动。"
            updateMenu()
            return
        }
        // A successful termination request may still be cancelled inside ChatGPT.
        let timer = Timer(timeInterval: quitTimeout, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.cancelRestart()
            }
        }
        restartTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        updateMenu()
    }

    private func finishRestartIfReady() {
        guard let restarting, restarting.isTerminated, session == nil else { return }
        cancelRestart()
        if clients.isEmpty { startEnhancedClient() }
    }

    @objc private func cancelRestart() {
        restartTimer?.invalidate()
        restartTimer = nil
        restarting = nil
        updateMenu()
    }

    @objc private func openChatGPT() {
        NSWorkspace.shared.openApplication(at: appURL, configuration: .init()) { _, error in
            if let error {
                DispatchQueue.main.async {
                    NSAlert(error: error).runModal()
                }
            }
        }
    }

    @objc private func toggleLogin() {
        let service = SMAppService.mainApp
        do {
            switch service.status {
            case .enabled, .requiresApproval:
                try service.unregister()
            default:
                try service.register()
            }
        } catch {
            let alert = NSAlert(error: error)
            alert.messageText = "无法更改登录项"
            alert.runModal()
        }
        updateLoginItem()
    }

    @objc private func openLoginSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    @objc private func requestQuit() {
        if quitWithClient {
            quitWithClient = false
            updateMenu()
            return
        }
        if session == nil {
            cancelRestart()
            NSApp.terminate(nil)
            return
        }
        let alert = NSAlert()
        alert.messageText = "随 ChatGPT 一起退出？"
        alert.informativeText = "立即断开连接可能关闭 ChatGPT。为保留正在进行的任务，Codex Pulse 将继续工作，直到你退出 ChatGPT。"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "随 ChatGPT 退出")
        NSApp.activate()
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        cancelRestart()
        if session == nil {
            NSApp.terminate(nil)
        } else {
            quitWithClient = true
            updateMenu()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openClient()
        return true
    }
}
