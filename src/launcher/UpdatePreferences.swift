import SwiftUI

@MainActor
final class SoftwareUpdater: ObservableObject {
    private let defaults: UserDefaults
    private var timer: Timer?
    private let session = URLSession(configuration: .ephemeral)
    let currentVersion: String
    @Published var automatic: Bool {
        didSet {
            defaults.set(automatic, forKey: "automaticUpdateChecks")
            schedule()
        }
    }
    @Published private(set) var checked: Date?
    @Published private(set) var available: PulseRelease?
    @Published private(set) var notes = ""
    @Published private(set) var message: AppMessage?
    @Published private(set) var loadingNotes = false
    @Published private(set) var checking = false
    @Published private(set) var progress: Double?
    @Published private(set) var dismissed = false

    init(defaults: UserDefaults = .standard, currentVersion: String) {
        self.defaults = defaults
        self.currentVersion = currentVersion
        defaults.register(defaults: ["automaticUpdateChecks": true])
        automatic = defaults.bool(forKey: "automaticUpdateChecks")
        checked = defaults.object(forKey: "lastUpdateCheck") as? Date
        if let version = defaults.string(forKey: "availableUpdate") {
            do {
                let cached = try PulseRelease(version: version)
                if try cached.isNewer(than: currentVersion) {
                    available = cached
                    dismissed = defaults.bool(forKey: "dismissedUpdate")
                    notes = defaults.string(forKey: "updateNotes") ?? ""
                }
            } catch {
                message = updateMessage(error)
            }
        }
    }

    private func updateMessage(_ error: Error) -> AppMessage {
        if let update = error as? UpdateError { return update.message }
        return AppMessage(error.localizedDescription, error.localizedDescription)
    }

    func schedule() {
        timer?.invalidate()
        guard automatic, !checking else { return }
        let day: TimeInterval = 24 * 60 * 60
        let lastAttempt = defaults.object(forKey: "updateAttempt") as? Date ?? .distantPast
        let delay = max(0, day + lastAttempt.timeIntervalSinceNow)
        timer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
    }

    enum CheckReason { case automatic, manual }

    func check(_ reason: CheckReason = .automatic) {
        guard !checking, progress == nil else { return }
        checking = true
        message = nil
        defaults.set(Date(), forKey: "updateAttempt")
        Task {
            defer {
                checking = false
                schedule()
            }
            do {
                let latest = try await PulseRelease.latest(using: session)
                let newer = try latest.isNewer(than: currentVersion)
                checked = Date()
                defaults.set(checked, forKey: "lastUpdateCheck")
                let skipped = defaults.string(forKey: "skippedUpdate") == latest.tag
                if newer && (reason == .manual || !skipped) {
                    if available != latest { notes = "" }
                    available = latest
                    dismissed = false
                    if notes.isEmpty || notes == "更新说明加载失败，请查看发布页。" {
                        loadingNotes = true
                        do {
                            notes = String(try await latest.notes(using: session).prefix(1200))
                        } catch {
                            notes = ""
                            message = updateMessage(error)
                        }
                        loadingNotes = false
                    }
                } else {
                    available = nil
                    notes = ""
                    message = newer
                        ? AppMessage("已跳过 \(latest.tag)", "Skipped \(latest.tag)")
                        : AppMessage("当前已是最新版本", "You’re up to date.")
                }
                defaults.set(available?.version, forKey: "availableUpdate")
                defaults.set(notes, forKey: "updateNotes")
                defaults.set(dismissed, forKey: "dismissedUpdate")
            } catch {
                let detail = updateMessage(error)
                message = AppMessage("检查失败 · " + detail.chinese, "Check failed · " + detail.english)
            }
        }
    }

    func later() {
        dismissed = true
        defaults.set(true, forKey: "dismissedUpdate")
    }

    func skip() {
        guard let available else { return }
        defaults.set(available.tag, forKey: "skippedUpdate")
        defaults.removeObject(forKey: "availableUpdate")
        self.available = nil
        message = AppMessage("已跳过 \(available.tag)，手动检查可再次查看。", "Skipped \(available.tag). Check manually to see it again.")
    }

    func install(launcher: Launcher) {
        guard let available, !checking, progress == nil else { return }
        guard launcher.canInstallUpdate else {
            message = AppMessage(
                "请先保存工作，按 ⌘Q 退出 ChatGPT，保留 Codex Pulse 运行，再点安装。",
                "Save your work, press ⌘Q to quit ChatGPT, keep Codex Pulse open, then click Install."
            )
            return
        }
        let language = launcher.language
        let alert = NSAlert()
        alert.messageText = language.text(
            "下载并安装 Codex Pulse \(available.tag)？",
            "Download and install Codex Pulse \(available.tag)?"
        )
        alert.informativeText = language.text(
            "校验通过后将替换本机应用并退出 Codex Pulse。重新打开应用即可使用新版。设置、历史和 SSH 授权会保留。",
            "After verification, Codex Pulse will replace the app and quit. Reopen it to use the update. Your settings, history and SSH permissions will be preserved."
        )
        alert.addButton(withTitle: language.text("取消", "Cancel"))
        alert.addButton(withTitle: language.text("下载并安装", "Download and install"))
        alert.window.level = .modalPanel
        NSApp.activate()
        guard alert.runModal() == .alertSecondButtonReturn, launcher.canInstallUpdate else { return }
        guard let encoded = Bundle.main.object(forInfoDictionaryKey: "PulseUpdatePublicKey") as? String,
              let key = Data(base64Encoded: encoded) else {
            message = AppMessage("应用缺少更新公钥，无法安装。", "Cannot install the update. The public key is missing.")
            return
        }
        progress = 0
        message = nil
        let target = Bundle.main.bundleURL
        Task {
            defer {
                progress = nil
                schedule()
            }
            do {
                try await available.downloadAndInstall(using: session, publicKey: key, over: target) { [weak self] fraction in
                    Task { @MainActor in
                        guard let self, let previous = self.progress, fraction > previous else { return }
                        self.progress = fraction
                        if fraction == 1 { self.message = AppMessage("正在验证应用并安装…", "Verifying and installing…") }
                    }
                }
                NSWorkspace.shared.activateFileViewerSelecting([target])
                NSApp.terminate(nil)
            } catch {
                let detail = updateMessage(error)
                message = AppMessage("更新失败 · " + detail.chinese, "Update failed · " + detail.english)
            }
        }
    }
}

struct UpdateNotice: View {
    @ObservedObject var updater: SoftwareUpdater
    @Environment(\.pulseLanguage) private var language
    let show: () -> Void

    var body: some View {
        if let release = updater.available, !updater.dismissed {
            HStack {
                Button(language.text("发现新版 \(release.tag) · 查看更新", "Update available · View \(release.tag)"), action: show)
                    .buttonStyle(.link)
                Spacer()
                Button(language.text("稍后", "Later"), action: updater.later).buttonStyle(.plain)
            }
            .font(.callout)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(Color.accentColor.opacity(0.08))
        }
    }
}

struct UpdatePreferences: View {
    @ObservedObject var updater: SoftwareUpdater
    @Environment(\.pulseLanguage) private var language
    let launcher: Launcher

    private var releaseNotes: String {
        if updater.loadingNotes { return language.text("正在读取更新说明…", "Loading release notes…") }
        if updater.notes.isEmpty || updater.notes == "更新说明加载失败，请查看发布页。" {
            return language.text("更新说明加载失败，请查看发布页。", "Could not load notes. See the release page.")
        }
        return updater.notes
    }

    var body: some View {
        HStack {
            let label = language.text("每天自动检查正式版", "Check for stable updates daily")
            Text(label)
            Spacer()
            Toggle(label, isOn: $updater.automatic).labelsHidden()
        }
        HStack {
            Text(language.text("当前 v", "Installed v") + updater.currentVersion)
            Spacer()
            let label = updater.checking
                ? language.text("正在检查…", "Checking…")
                : language.text("检查更新", "Check for updates")
            Button(label) { updater.check(.manual) }
                .disabled(updater.checking || updater.progress != nil)
        }
        if let date = updater.checked {
            Text(language.text("上次检查 · ", "Last checked · ") + language.dateAndTime(date))
                .font(.caption).foregroundStyle(.secondary)
        }
        if let release = updater.available {
            Divider()
            HStack {
                Text(language.text("新版 ", "Available ") + release.tag).bold()
                Spacer()
                Link(language.text("发布页 ↗", "Release page ↗"), destination: release.page)
            }
            Text(verbatim: releaseNotes)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            if let progress = updater.progress {
                ProgressView(value: progress)
                Text(language.text("下载进度 ", "Downloading · ") + progress.formatted(.percent)).font(.caption)
            } else {
                HStack {
                    Button(language.text("下载并安装…", "Download and install…")) { updater.install(launcher: launcher) }
                        .buttonStyle(.borderedProminent)
                    Button(language.text("跳过此版本", "Skip this version"), action: updater.skip)
                }.disabled(updater.checking)
            }
        }
        if let message = updater.message {
            Text(message.text(in: language)).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
        Text(language.text(
            "仅向 GitHub 查询版本与更新说明。确认后才下载安装包，并校验发布签名和 SHA-256。",
            "Checks GitHub for releases and notes. Downloads require confirmation. Codex Pulse then verifies the signature and SHA-256 checksum."
        ))
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}
