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
    @Published private(set) var message = ""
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
                message = error.localizedDescription
            }
        }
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
        message = ""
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
                    notes = "正在读取更新说明…"
                    available = latest
                    dismissed = false
                    do {
                        notes = String(try await latest.notes(using: session).prefix(1200))
                    } catch {
                        notes = "更新说明加载失败，请查看发布页。"
                    }
                } else {
                    available = nil
                    notes = ""
                    message = newer ? "已跳过 \(latest.tag)" : "当前已是最新版本"
                }
                defaults.set(available?.version, forKey: "availableUpdate")
                defaults.set(notes, forKey: "updateNotes")
                defaults.set(dismissed, forKey: "dismissedUpdate")
            } catch {
                message = "检查失败 · " + error.localizedDescription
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
        message = "已跳过 \(available.tag)，手动检查可再次查看。"
    }

    func install(launcher: Launcher) {
        guard let available, !checking, progress == nil else { return }
        guard launcher.canInstallUpdate else {
            message = "请先保存工作，按 ⌘Q 退出 ChatGPT，保留 Codex Pulse 运行，再点安装。"
            return
        }
        let alert = NSAlert()
        alert.messageText = "下载并安装 Codex Pulse \(available.tag)？"
        alert.informativeText = "校验通过后将替换本机应用并退出 Codex Pulse。重新打开应用即可使用新版。设置、历史和 SSH 授权会保留。"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "下载并安装")
        alert.window.level = .modalPanel
        NSApp.activate()
        guard alert.runModal() == .alertSecondButtonReturn, launcher.canInstallUpdate else { return }
        guard let encoded = Bundle.main.object(forInfoDictionaryKey: "PulseUpdatePublicKey") as? String,
              let key = Data(base64Encoded: encoded) else {
            message = "应用缺少更新公钥，无法安装。"
            return
        }
        progress = 0
        message = ""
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
                        if fraction == 1 { self.message = "正在验证应用并安装…" }
                    }
                }
                NSWorkspace.shared.activateFileViewerSelecting([target])
                NSApp.terminate(nil)
            } catch {
                message = "更新失败 · " + error.localizedDescription
            }
        }
    }
}

struct UpdateNotice: View {
    @ObservedObject var updater: SoftwareUpdater
    let show: () -> Void

    var body: some View {
        if let release = updater.available, !updater.dismissed {
            HStack {
                Button("发现新版 \(release.tag) · 查看更新", action: show)
                    .buttonStyle(.link)
                Spacer()
                Button("稍后", action: updater.later).buttonStyle(.plain)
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
    let launcher: Launcher

    var body: some View {
        HStack {
            Text("每天自动检查正式版")
            Spacer()
            Toggle("每天自动检查正式版", isOn: $updater.automatic).labelsHidden()
        }
        HStack {
            Text("当前 v" + updater.currentVersion)
            Spacer()
            Button(updater.checking ? "正在检查…" : "检查更新") { updater.check(.manual) }
                .disabled(updater.checking || updater.progress != nil)
        }
        if let date = updater.checked {
            Text("上次检查 · " + date.formatted(date: .abbreviated, time: .shortened))
                .font(.caption).foregroundStyle(.secondary)
        }
        if let release = updater.available {
            Divider()
            HStack {
                Text("新版 " + release.tag).bold()
                Spacer()
                Link("发布页 ↗", destination: release.page)
            }
            Text(verbatim: updater.notes).font(.callout).fixedSize(horizontal: false, vertical: true)
            if let progress = updater.progress {
                ProgressView(value: progress)
                Text("下载进度 " + progress.formatted(.percent)).font(.caption)
            } else {
                HStack {
                    Button("下载并安装…") { updater.install(launcher: launcher) }
                        .buttonStyle(.borderedProminent)
                    Button("跳过此版本", action: updater.skip)
                }.disabled(updater.checking)
            }
        }
        if !updater.message.isEmpty {
            Text(updater.message).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
        Text("仅向 GitHub 查询版本与更新说明。确认后才下载安装包，并校验发布签名和 SHA-256。")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}
