import AppKit
import SwiftUI

private struct PulseLanguageKey: EnvironmentKey {
    static let defaultValue = AppLanguage.chinese
}

extension EnvironmentValues {
    var pulseLanguage: AppLanguage {
        get { self[PulseLanguageKey.self] }
        set { self[PulseLanguageKey.self] = newValue }
    }
}

final class PulsePanel: NSPanel {
    private let dismiss: () -> Void
    private var outsideClick: Any?
    private var pinned = false
    override var canBecomeKey: Bool { true }

    init(view: PulseView, anchor: NSStatusBarButton, dismiss: @escaping () -> Void) {
        self.dismiss = dismiss
        super.init(contentRect: NSRect(x: 0, y: 0, width: 420, height: 660),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        hidesOnDeactivate = false
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        contentView = host
        setPinned(false, anchor: anchor)
        outsideClick = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) {
            [weak self] _ in
            guard let self, !self.pinned else { return }
            self.dismiss()
        }
    }

    func setPinned(_ enabled: Bool, anchor: NSStatusBarButton?) {
        pinned = enabled
        isMovableByWindowBackground = enabled
        guard !enabled, let anchor, let window = anchor.window, let screen = window.screen else { return }
        let button = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        let bounds = screen.visibleFrame.insetBy(dx: 8, dy: 8)
        // AppKit can report the status item below the screen before it is positioned.
        let belowButton = button.minY - 5
        let positioned = screen.frame.intersects(button) && belowButton > bounds.minY
        let top = positioned ? min(belowButton, bounds.maxY) : bounds.maxY
        let height = min(660, top - bounds.minY)
        let centerX = positioned ? button.midX : bounds.maxX
        let left = max(bounds.minX, min(centerX - frame.width / 2, bounds.maxX - frame.width))
        setFrame(NSRect(x: left, y: top - height, width: frame.width, height: height), display: true)
    }

    override func cancelOperation(_ sender: Any?) {
        dismiss()
    }

    override func orderOut(_ sender: Any?) {
        if let outsideClick { NSEvent.removeMonitor(outsideClick) }
        outsideClick = nil
        super.orderOut(sender)
    }
}

struct PulseView: View {
    @ObservedObject var launcher: Launcher
    private var language: AppLanguage { launcher.language }
    @ObservedObject var monitor: UsageMonitor
    private enum Page { case dashboard, preferences, machines }
    @State private var page = Page.dashboard

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if page == .dashboard {
                UpdateNotice(updater: launcher.updater) {
                    launcher.updateLoginItem()
                    page = .preferences
                }
            }
            ScrollView {
                switch page {
                case .dashboard:
                    dashboard
                case .preferences:
                    PreferencesView(launcher: launcher)
                case .machines:
                    RemotePreferences(launcher: launcher)
                        .controlSize(.small)
                        .toggleStyle(.switch)
                        .padding(14)
                        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
                        .padding(16)
                }
            }
            .id(page)
            Divider()
            footer
        }
        .environment(\.locale, language.locale)
        .environment(\.pulseLanguage, language)
        .background(Color(nsColor: .windowBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 17))
        .overlay(RoundedRectangle(cornerRadius: 17).strokeBorder(.primary.opacity(0.14)))
    }

    private var header: some View {
        HStack(spacing: 10) {
            if page != .dashboard {
                Button { page = .dashboard } label: { Image(systemName: "chevron.left") }
                    .help(language.text("返回统计", "Back to usage"))
                Text(page == .machines ? language.text("远程机器", "Remote machines") : language.text("偏好设置", "Preferences")).font(.headline)
            } else {
                Image(systemName: "waveform.path.ecg")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 28, height: 28)
                    .background(.blue.gradient, in: RoundedRectangle(cornerRadius: 8))
                Text("Codex Pulse").font(.system(size: 15, weight: .semibold))
            }
            Spacer(minLength: 5)
            if page == .dashboard {
                HStack(spacing: 5) {
                    Circle().fill(Color(nsColor: launcher.controls.color)).frame(width: 7, height: 7)
                    Text(launcher.controls.status).font(.caption).foregroundStyle(.secondary)
                }
            }
            Button { launcher.pinned.toggle() } label: {
                Image(systemName: launcher.pinned ? "pin.fill" : "pin")
                    .foregroundStyle(launcher.pinned ? Color.accentColor : .secondary)
                    .frame(width: 22, height: 26)
            }
            .help(launcher.pinned
                  ? language.text("取消固定", "Unpin window")
                  : language.text("固定窗口，拖动标题栏可移动", "Pin window and drag its title bar to move"))
            if page != .dashboard {
                Button(action: launcher.dismissPanel) { Image(systemName: "xmark").frame(width: 22, height: 26) }
                    .help(language.text("收起窗口", "Close panel"))
            } else {
                Button {
                    launcher.updateLoginItem()
                    page = .preferences
                } label: { Image(systemName: "gearshape").frame(width: 22, height: 26) }
                .help(language.text("偏好设置", "Preferences"))
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .frame(height: 52)
    }

    private var dashboard: some View {
        VStack(spacing: 0) {
            let controls = launcher.controls
            if controls.detail != nil || controls.restart != nil || controls.showStandard {
                VStack(alignment: .leading, spacing: 6) {
                    if let detail = controls.detail { Text(detail).font(.callout).foregroundStyle(.secondary) }
                    if let restart = controls.restart { Button(restart, action: launcher.requestRestart) }
                    if controls.showStandard { Button(language.text("打开原版 ChatGPT", "Open standard ChatGPT"), action: launcher.openChatGPT) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.top, 12)
            }
            sourcePicker
            if let message = monitor.notificationError {
                Text(language.text("通知发送失败，", "Notification failed · ") + message)
                    .foregroundStyle(.orange).padding(.horizontal)
            }
            if let message = monitor.cacheError {
                Text(language.historyMessage(message)).font(.callout).foregroundStyle(.orange).padding(.horizontal)
            }
            if let error = monitor.error, launcher.dashboardHostId != nil {
                remoteNotice(language.historyMessage(error))
            } else if let error = monitor.error {
                VStack(spacing: 10) {
                    Text(language.historyMessage(error)).foregroundStyle(.secondary)
                    Button(language.text("重新读取", "Refresh"), action: monitor.retry)
                }.padding()
            }
            if let snapshot = monitor.snapshot {
                UsageView(snapshot: snapshot, days: $monitor.days, refresh: monitor.refresh,
                          remote: launcher.dashboardHostId != nil)
            } else if monitor.error == nil {
                ProgressView(language.text("正在读取用量…", "Loading usage…")).controlSize(.small).padding(.vertical, 60)
            } else if dashboardMachine?.canRead == true {
                VStack(spacing: 12) {
                    UsagePeriodPicker(days: $monitor.days)
                    Label(language.text("此时段暂无离线统计", "No offline data for this period"), systemImage: "clock.arrow.circlepath")
                        .font(.headline)
                    Text(language.text(
                        "成功读取后会在本机保存汇总，可切换时段查看已有记录。",
                        "After a successful refresh, your Mac saves a summary. Try another period for existing data."
                    ))
                        .font(.callout).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(22)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func remoteNotice(_ error: String) -> some View {
        let target = dashboardMachine
        let color = target?.statusColor ?? .orange
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                let status = target?.statusLabel(in: language)
                    ?? language.text("远程统计不可用", "Remote usage unavailable")
                Label(status, systemImage: target?.statusIcon ?? "exclamationmark.triangle")
                    .font(.headline)
                    .foregroundStyle(color)
                Spacer()
                if let last = target?.lastConnection(in: language) {
                    Text(last).font(.caption).foregroundStyle(.secondary)
                }
            }
            Text(verbatim: error).font(.callout).fixedSize(horizontal: false, vertical: true)
            HStack {
                if let target {
                    if target.status == .busy {
                        ProgressView().controlSize(.small)
                    } else if target.isDisabled && target.canRead {
                        Button(language.text("恢复使用", "Resume")) { launcher.toggleRemoteAccess(target) }
                    } else if target.status == .deployment {
                        Button(language.text("重新部署…", "Redeploy…")) { launcher.confirmAuthorization(target) }
                    } else if target.canRead {
                        let retryLabel = target.canReconnect
                            ? language.text("重新连接", "Reconnect")
                            : language.text("重新读取", "Refresh")
                        Button(retryLabel, action: monitor.retry)
                            .buttonStyle(.borderedProminent)
                    } else if target.canAuthorize {
                        Button(language.text("授权并安装…", "Authorize and install…")) { launcher.confirmAuthorization(target) }
                    }
                }
                Button(language.text("切换本机", "Use this Mac")) { launcher.source = .local }
                Button(language.text("管理机器", "Manage hosts")) { page = .machines }
            }
            .controlSize(.small)
            if let savedAt = monitor.cachedAt {
                Divider()
                Label(language.text("离线缓存 · ", "Offline data · ") + language.dateAndTime(savedAt),
                      systemImage: "clock.arrow.circlepath")
                    .font(.caption).foregroundStyle(.secondary)
                Text(language.text(
                    "统计时段以缓存时间为准，不显示实时额度，也不会触发提醒。",
                    "The period ends at the saved time. Offline data excludes live quota and never triggers alerts."
                ))
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(color.opacity(0.23)))
        .padding(.horizontal, 16)
        .padding(.top, 12)
    }

    private var dashboardMachine: RemoteMachine? {
        launcher.dashboardHostId.flatMap(launcher.machine)
    }

    private var sourcePicker: some View {
        let current = launcher.currentHostId.flatMap(launcher.machine)
        let defaultName = launcher.currentHostId == nil
            ? language.text("本机", "This Mac")
            : language.text("远程机器", "Remote machines")
        let name = current?.sourceLabel(in: language) ?? defaultName
        let currentLabel = launcher.controls.resolvingSource ? language.text("正在识别", "Detecting") : name
        return Picker(language.text("统计来源", "Source"), selection: $launcher.source) {
            Text(language.text("跟随会话 · ", "Follow chat · ") + currentLabel).tag(DashboardSource.current)
            Text(language.text("本机", "This Mac")).tag(DashboardSource.local)
            ForEach(launcher.machines.filter(\.canRead)) { machine in
                Text(verbatim: machine.sourceLabel(in: language)).tag(DashboardSource.remote(machine.id))
            }
            if case let .remote(id) = launcher.source, dashboardMachine?.canRead != true {
                let unavailable = language.text("远程机器 · 不可用", "Remote · Unavailable")
                Text(verbatim: dashboardMachine?.sourceLabel(in: language) ?? unavailable)
                    .tag(DashboardSource.remote(id))
            }
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .padding(.top, 12)
    }

    private var footer: some View {
        HStack {
            if let primary = launcher.controls.primary {
                Button(action: launcher.openClient) {
                    ViewThatFits(in: .horizontal) {
                        Label(primary, systemImage: "arrow.up.forward.app").fixedSize()
                        Image(systemName: "arrow.up.forward.app").accessibilityLabel(primary)
                    }
                }
                .help(primary)
            }
            Spacer()
            Button(action: launcher.showAnalysis) {
                Label(language.text("详细统计", "Analytics"), systemImage: "chart.bar.xaxis")
            }
            Spacer()
            Button(action: launcher.requestQuit) { Label(launcher.controls.quit, systemImage: "power") }
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 18)
        .frame(height: 43)
    }
}

private extension RemoteMachine {
    func sourceLabel(in language: AppLanguage) -> String { alias + " · " + statusLabel(in: language) }
}
