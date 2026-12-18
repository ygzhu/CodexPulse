import AppKit
import ServiceManagement
import SwiftUI
import UserNotifications

struct ClientControls {
    var status: String
    var color = NSColor.secondaryLabelColor
    var detail: String?
    var primary: String?
    var restart: String?
    var showStandard = false
    var resolvingSource = false
    var quit: String

    init(language: AppLanguage) {
        status = language.text("客户端未运行", "Client not running")
        primary = language.text("启动 ChatGPT 并启用增强", "Start with enhancements")
        quit = language.text("退出 Codex Pulse", "Quit Codex Pulse")
    }
}

enum DashboardSource: Hashable {
    case current
    case local
    case remote(String)
}

@main
@MainActor
final class Launcher: NSObject, NSApplicationDelegate, ObservableObject {
    private let bundleID = "com.openai.codex"
    private let appURL = URL(fileURLWithPath: "/Applications/ChatGPT.app")
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let runningApplications: (String) -> [NSRunningApplication]
    let updater = SoftwareUpdater(currentVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
    var canInstallUpdate: Bool { session == nil && restarting == nil && clients.isEmpty }

    private var panel: PulsePanel?
    private var analysisWindow: AnalysisWindow?
    private var session: HostSession?
    private var launchFailure: AppMessage?
    private var restarting: NSRunningApplication?
    private var restartTimer: Timer?
    private var quitWithClient = false
    private let quitTimeout: TimeInterval = 15
    private var monitoredThread: String?
    @Published private(set) var currentHostId: String?
    @Published private(set) var machines: [RemoteMachine] = []
    @Published private(set) var machineError: String?
    @Published var source: DashboardSource = .current {
        didSet {
            guard source != oldValue else { return }
            let selected = dashboardHostId.flatMap(machine)
            configureMonitor(retryRemote: selected?.canReconnect == true)
        }
    }

    var dashboardHostId: String? {
        switch source {
        case .current: currentHostId
        case .local: nil
        case .remote(let id): id
        }
    }

    func machine(_ id: String) -> RemoteMachine? {
        machines.first { $0.id == id }
    }

    @Published private(set) var controls = ClientControls(language: .chinese)
    @Published private(set) var loginStatus = SMAppService.Status.notRegistered
    @Published private(set) var permissionNote: AppMessage?
    @Published var pinned = false {
        didSet { panel?.setPinned(pinned, anchor: statusItem.button) }
    }
    var language: AppLanguage { composer.selectedLanguage }

    @Published var composer = ComposerSettings() {
        didSet {
            guard oldValue != composer else { return }
            do {
                UserDefaults.standard.set(try JSONEncoder().encode(composer), forKey: "composer")
                try session?.sendSettings(composer)
            } catch {
                NSAlert(error: error).runModal()
            }
            if oldValue.selectedLanguage != language {
                monitor.language = language
                updateControls()
            }
            updateAppearance()
            if oldValue.refreshSeconds != composer.refreshSeconds { configureMonitor() }
        }
    }
    @Published var reminders = ReminderSettings() {
        didSet {
            guard oldValue != reminders else { return }
            do {
                UserDefaults.standard.set(try JSONEncoder().encode(reminders), forKey: "reminders")
            } catch {
                NSAlert(error: error).runModal()
            }
            configureMonitor()
        }
    }
    private lazy var monitor = UsageMonitor(readRemote: { [weak self] id, days, thread, retry in
        guard let session = self?.session else { throw HistoryError(.closed) }
        return try await session.readHistory(hostId: id, days: days, thread: thread, retry: retry)
    }) { [weak self] remaining in
        let button = self?.statusItem.button
        if let remaining {
            button?.contentTintColor = remaining <= 10 ? .systemRed : .systemOrange
        } else {
            button?.contentTintColor = nil
        }
    }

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
        let button = statusItem.button
        button?.image = NSImage(systemSymbolName: "waveform.path.ecg", accessibilityDescription: "Codex Pulse")
        button?.target = self
        button?.action = #selector(togglePanel)
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            center.addObserver(self, selector: #selector(clientChanged), name: name, object: nil)
        }
        center.addObserver(self, selector: #selector(cancelRestart), name: NSWorkspace.willPowerOffNotification, object: nil)
        do {
            let defaults = UserDefaults.standard
            if let data = defaults.data(forKey: "composer") {
                composer = try JSONDecoder().decode(ComposerSettings.self, from: data)
            }
            if let data = defaults.data(forKey: "reminders") {
                reminders = try JSONDecoder().decode(ReminderSettings.self, from: data)
            }
        } catch {
            let alert = NSAlert(error: error)
            alert.messageText = language.text("无法读取偏好设置", "Unable to read preferences")
            alert.runModal()
        }
        updateControls()
        updater.schedule()
        if !loginLaunch && clients.isEmpty { startEnhancedClient() }
    }

    @objc func togglePanel() {
        if panel != nil {
            dismissPanel()
            return
        }
        guard let button = statusItem.button else { return }
        updateLoginItem()
        updateControls()
        let content = PulseView(launcher: self, monitor: monitor)
        let window = PulsePanel(view: content, anchor: button) { [weak self] in self?.dismissPanel() }
        panel = window
        updateAppearance()
        window.makeKeyAndOrderFront(nil)
        configureMonitor()
    }

    func dismissPanel() {
        panel?.orderOut(nil)
        panel = nil
        pinned = false
        configureMonitor()
    }

    func showAnalysis() {
        if !pinned { dismissPanel() }
        if analysisWindow == nil { analysisWindow = AnalysisWindow(launcher: self) }
        updateAppearance()
        analysisWindow?.present()
    }

    func analysisClosed() {
        analysisWindow = nil
    }

    func readAnalysis(_ interval: AnalysisInterval, targets: [String: String]) async throws -> AnalysisReport {
        if targets.keys.allSatisfy(\.isEmpty) {
            return try await Task.detached(priority: .userInitiated) {
                try readPulseReport("analysis", query: interval)
            }.value
        }
        guard let session else { throw HistoryError(.closed) }
        return try await session.analyze(range: interval, targets: targets)
    }

    private func updateAppearance() {
        let appearance: NSAppearance?
        switch composer.theme {
        case "light": appearance = NSAppearance(named: .aqua)
        case "dark": appearance = NSAppearance(named: .darkAqua)
        default: appearance = nil
        }
        panel?.appearance = appearance
        analysisWindow?.window?.appearance = appearance
    }

    private var monitoredHostId: String? {
        // When the panel closes, only the current conversation needs alerts.
        panel == nil ? currentHostId : dashboardHostId
    }

    private var blockedReason: String? {
        guard let hostId = monitoredHostId else { return nil }
        let target = machine(hostId)
        if target?.canRead == true { return nil }
        return machineError ?? target?.message ?? HistoryIssue.needsApproval.rawValue
    }

    private func configureMonitor(invalidateRemote: Bool = false, retryRemote: Bool = false) {
        // Browsing another source must never send the active thread to it.
        let hostId = monitoredHostId
        let thread = hostId == currentHostId ? monitoredThread : nil
        let waitingForSource = source == .current && controls.resolvingSource
        monitor.configure(visible: panel != nil && !waitingForSource, thread: thread,
                          refreshSeconds: composer.refreshSeconds, reminders: reminders,
                          hostId: hostId, blockedReason: blockedReason,
                          invalidateRemote: invalidateRemote, retryRemote: retryRemote)
    }

    func setNotifications(_ enabled: Bool) {
        permissionNote = nil
        if !enabled {
            reminders.notifications = false
            return
        }
        Task {
            do {
                let allowed = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])
                reminders.notifications = allowed
                if !allowed {
                    permissionNote = AppMessage("请在系统设置的「通知」中允许 Codex Pulse 发送通知。",
                                                "Allow Codex Pulse notifications in System Settings.")
                }
            } catch {
                permissionNote = AppMessage(error.localizedDescription, error.localizedDescription)
            }
        }
    }

    private func updateControls() {
        var next = ClientControls(language: language)
        let running = clients
        let connectedClient = running.first { $0.processIdentifier == session?.clientPID }
        let canRestart = running.count == 1 && running.first?.bundleURL == appURL
        let failure = session?.failure ?? launchFailure
        var note: String?
        var color = NSColor.systemOrange
        if restarting != nil {
            next.status = language.text("正在等待 ChatGPT 退出", "Waiting for ChatGPT to quit")
            note = language.text("如果已取消退出，请取消本次重启。", "If you chose to keep ChatGPT open, cancel the restart.")
        } else if let failure {
            next.status = language.text("连接失败", "Connection failed")
            color = .systemRed
            note = failure.text(in: language)
        } else if let session {
            switch session.state {
            case .started:
                next.status = language.text("正在连接", "Connecting")
            case .waiting:
                next.status = language.text("等待会话", "Waiting for a conversation")
                note = language.text(
                    "请打开对话。若仍无图标，请检查版本兼容性。",
                    "Open a conversation. If the icons are missing, check client compatibility."
                )
            case .reading:
                next.status = language.text("正在读取会话数据", "Reading conversation")
                next.resolvingSource = true
            case .connected:
                next.status = language.text("客户端已连接", "Client connected")
                color = .systemGreen
            case .unavailable:
                next.status = language.text("会话数据不可用", "Data unavailable")
                note = language.text("请悬停查看原因，或切换对话。", "Hover for details or switch conversations.")
            case .missingControls, .failed, .workerStopped, .disconnected:
                next.status = language.text("连接失败", "Connection failed")
            }
        } else if running.isEmpty {
            color = .secondaryLabelColor
        } else {
            next.status = language.text("需要重新启动客户端", "Restart required")
            if !canRestart { note = language.text("请手动退出所有 ChatGPT 实例后再启动。", "Quit all ChatGPT instances before restarting.") }
        }

        if quitWithClient { note = language.text("ChatGPT 退出后，Codex Pulse 也将退出。", "Codex Pulse will quit when ChatGPT closes.") }
        next.color = color
        next.detail = note
        if !running.isEmpty { next.primary = language.text("显示 ChatGPT", "Show ChatGPT") }
        if restarting != nil || (running.isEmpty && session != nil) { next.primary = nil }
        let needsRestart = session == nil || (failure != nil && connectedClient != nil)
        if restarting != nil {
            next.restart = language.text("取消重启", "Cancel restart")
        } else if canRestart && needsRestart {
            next.restart = language.text("重新启动并启用增强…", "Restart with enhancements…")
        }
        next.showStandard = failure != nil && session == nil && running.isEmpty
        if quitWithClient { next.quit = language.text("取消随 ChatGPT 退出", "Cancel scheduled quit") }
        let resolvingChanged = controls.resolvingSource != next.resolvingSource
        controls = next
        statusItem.button?.toolTip = "Codex Pulse · " + next.status
        let thread = failure == nil && connectedClient != nil ? session?.thread : nil
        let previousReason = blockedReason
        let previousMachine = monitoredHostId.flatMap(machine)
        let previousSelection = dashboardHostId.flatMap(machine)
        if machineError != session?.machineError { machineError = session?.machineError }
        let updated = session?.machines ?? []
        if updated != machines { machines = updated }
        let host = session?.hostId
        let changed = host != currentHostId || monitoredThread != thread
        if host != currentHostId { currentHostId = host }
        monitoredThread = thread
        // A forgotten host must disappear from the picker. A conversation still
        // referring to that host follows its own authorization state.
        if session != nil, case let .remote(id) = source,
           previousSelection?.authorized == true, machine(id)?.authorized != true {
            source = .current
            return
        }
        let selected = monitoredHostId.flatMap(machine)
        let accessChanged = previousMachine?.authorized != selected?.authorized
            || previousMachine?.alias != selected?.alias
            || previousMachine?.isDisabled != selected?.isDisabled
        let statusChanged = selected?.status != previousMachine?.status
        let connectionChanged = statusChanged && (selected?.status == .ready
            || selected?.status == .deployment || selected?.canReconnect == true)
        if changed || resolvingChanged || previousReason != blockedReason || accessChanged || connectionChanged {
            configureMonitor(invalidateRemote: accessChanged)
        }
    }

    func updateLoginItem() {
        loginStatus = SMAppService.mainApp.status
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
        updateControls()
    }

    func openClient() {
        if !pinned { dismissPanel() }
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
        guard updater.progress == nil, canInstallUpdate else { return }
        launchFailure = nil
        let host = HostSession()
        session = host
        do {
            try host.start(settings: composer, onChange: { [weak self] in
                self?.updateControls()
            }, onAuthorization: { [weak self, weak host] id in
                guard let self, let host, self.session === host, let target = self.machine(id) else { return }
                self.confirmAuthorization(target)
            }, onExit: { [weak self] code in
                self?.hostExited(code)
            })
        } catch {
            session = nil
            launchFailure = AppMessage(
                "无法启动 pulse-core，请检查 Codex Pulse 安装是否完整。",
                "Unable to start pulse-core. Check the Codex Pulse installation."
            )
        }
        updateControls()
    }

    private func hostExited(_ code: Int32) {
        session = nil
        if quitWithClient {
            NSApp.terminate(nil)
            return
        }
        if code != 0 {
            launchFailure = AppMessage(
                "连接进程已退出，请检查安装和兼容性。",
                "Connection process exited. Check the installation and client compatibility."
            )
        }
        finishRestartIfReady()
        updateControls()
    }

    func requestRestart() {
        guard updater.progress == nil else { return }
        if restarting != nil {
            cancelRestart()
            return
        }
        let running = clients
        guard running.count == 1, let client = running.first, client.bundleURL == appURL else { return }
        let alert = NSAlert()
        alert.messageText = language.text("重新启动 ChatGPT 并启用增强？", "Restart ChatGPT with enhancements?")
        alert.informativeText = language.text(
            "退出会中断正在进行的任务。请先保存工作，等任务完成后再继续。Codex Pulse 只会请求正常退出。",
            "Quitting interrupts active tasks. Save your work and wait for tasks to finish. Codex Pulse will request a normal quit."
        )
        alert.addButton(withTitle: language.text("稍后", "Later"))
        alert.addButton(withTitle: language.text("重新启动", "Restart"))
        NSApp.activate()
        guard alert.runModal() == .alertSecondButtonReturn, clients == [client] else { return }
        quitWithClient = false
        restarting = client
        guard client.terminate() else {
            cancelRestart()
            launchFailure = AppMessage(
                "无法请求退出。请在 ChatGPT 内按 ⌘Q 后再启动。",
                "Could not request a quit. Press ⌘Q in ChatGPT, then start it again."
            )
            updateControls()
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
        updateControls()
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
        updateControls()
    }

    func openChatGPT() {
        NSWorkspace.shared.openApplication(at: appURL, configuration: .init()) { _, error in
            if let error {
                DispatchQueue.main.async {
                    NSAlert(error: error).runModal()
                }
            }
        }
    }

    func toggleLogin() {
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
            alert.messageText = language.text("无法更改登录项", "Unable to change login item")
            alert.runModal()
        }
        updateLoginItem()
    }

    func openLoginSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    func requestQuit() {
        guard updater.progress == nil else { return }
        if quitWithClient {
            quitWithClient = false
            updateControls()
            return
        }
        if session == nil {
            cancelRestart()
            NSApp.terminate(nil)
            return
        }
        let alert = NSAlert()
        alert.messageText = language.text("随 ChatGPT 一起退出？", "Quit with ChatGPT?")
        alert.informativeText = language.text(
            "立即断开连接可能关闭 ChatGPT。为保留正在进行的任务，Codex Pulse 将继续工作，直到你退出 ChatGPT。",
            "Disconnecting now may close ChatGPT. To keep active tasks running, Codex Pulse will wait for you to quit ChatGPT."
        )
        alert.addButton(withTitle: language.text("取消", "Cancel"))
        alert.addButton(withTitle: language.text("随 ChatGPT 退出", "Quit with ChatGPT"))
        NSApp.activate()
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        cancelRestart()
        if session == nil {
            NSApp.terminate(nil)
        } else {
            quitWithClient = true
            updateControls()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openClient()
        return true
    }
}

extension Launcher {
    func refreshMachines() {
        do {
            try session?.send(HostCommand(action: .machines))
        } catch {
            showMachineError(error)
        }
    }

    func confirmAuthorization(_ target: RemoteMachine) {
        guard target.canAuthorize, NSApp.modalWindow == nil else { return }
        let alert = NSAlert()
        alert.messageText = language.text("为 \(target.alias) 启用远程统计？", "Enable remote statistics for \(target.alias)?")
        var explanation = language.text(
            "Codex Pulse 将通过 SSH 在该机器的当前用户目录安装或更新 pulse-core，读取 Codex 会话日志并创建统计缓存。仅将统计结果传回 Mac。",
            "Codex Pulse will use SSH to install or update pulse-core in your home directory on this machine. It reads Codex logs and caches usage there. Only statistics are sent back to your Mac."
        )
        if target.status == .changed {
            explanation = language.text(
                "请先核实 SSH 目标和登录用户。\n\n",
                "Check the SSH destination and login user first.\n\n"
            ) + explanation
        }
        alert.informativeText = explanation
        let label = language.text("允许自动更新此机器的组件", "Automatically update the component on this machine")
        let updates = NSButton(checkboxWithTitle: label, target: nil, action: nil)
        updates.state = target.authorized && !target.autoUpdate ? .off : .on
        updates.sizeToFit()
        alert.accessoryView = updates
        alert.addButton(withTitle: language.text("取消", "Cancel"))
        alert.addButton(withTitle: language.text("授权并安装", "Authorize and install"))
        alert.window.level = .modalPanel
        NSApp.activate()
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        sendMachineAction(.authorize, target: target, autoUpdate: updates.state == .on)
    }

    func setAutoUpdate(_ enabled: Bool, target: RemoteMachine) {
        sendMachineAction(.autoUpdate, target: target, autoUpdate: enabled)
    }

    func testConnection(_ target: RemoteMachine) {
        sendMachineAction(.test, target: target)
    }

    func toggleRemoteAccess(_ target: RemoteMachine) {
        sendMachineAction(target.isDisabled ? .enable : .disable, target: target)
    }

    func confirmForget(_ target: RemoteMachine) {
        guard NSApp.modalWindow == nil else { return }
        let alert = NSAlert()
        alert.messageText = language.text("忘记 \(target.alias)？", "Forget \(target.alias)?")
        alert.informativeText = language.text(
            "将清除此 Mac 上的授权和离线统计，并从统计来源中移除。不会连接远端或修改 SSH 配置。如果 Codex 仍列出该机器，以后可以重新授权。",
            "This removes access and offline summaries from your Mac and removes the machine from usage sources. It does not connect to the host or change SSH settings. If Codex still lists the machine, you can authorize it again."
        )
        alert.addButton(withTitle: language.text("取消", "Cancel"))
        alert.addButton(withTitle: language.text("忘记此机器", "Forget machine"))
        alert.window.level = .modalPanel
        NSApp.activate()
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        sendMachineAction(.forget, target: target)
    }

    func confirmUninstall(_ target: RemoteMachine) {
        guard NSApp.modalWindow == nil else { return }
        let alert = NSAlert()
        alert.messageText = language.text(
            "撤销授权并卸载 \(target.alias) 的组件？",
            "Revoke access and uninstall the component on \(target.alias)?"
        )
        alert.informativeText = language.text(
            "先清除本机授权与离线统计，再通过 SSH 删除匹配的 pulse-core。远端统计缓存和 Codex 日志会保留。即使连接失败，本机授权也会撤销。",
            "This clears local access and offline summaries, then removes the matching pulse-core over SSH. Remote usage caches and Codex logs stay in place. Local access is revoked even if SSH fails."
        )
        alert.addButton(withTitle: language.text("取消", "Cancel"))
        alert.addButton(withTitle: language.text("撤销并卸载", "Revoke and uninstall"))
        alert.window.level = .modalPanel
        NSApp.activate()
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        sendMachineAction(.uninstall, target: target)
    }

    private func sendMachineAction(_ action: HostCommand.Action, target: RemoteMachine, autoUpdate: Bool? = nil) {
        do {
            guard let session, machine(target.id)?.alias == target.alias else {
                throw HistoryError(.machineListChanged)
            }
            try session.send(HostCommand(action: action, hostId: target.id, alias: target.alias,
                                         autoUpdate: autoUpdate))
        } catch {
            showMachineError(error)
        }
    }

    private func showMachineError(_ error: Error) {
        let alert = NSAlert(error: error)
        if let problem = error as? HistoryError {
            alert.messageText = language.historyMessage(problem.error)
        }
        alert.runModal()
    }
}
