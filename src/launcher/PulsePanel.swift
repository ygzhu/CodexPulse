import AppKit
import SwiftUI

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
        .background(Color(nsColor: .windowBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 17))
        .overlay(RoundedRectangle(cornerRadius: 17).strokeBorder(.primary.opacity(0.14)))
    }

    private var header: some View {
        HStack(spacing: 10) {
            if page != .dashboard {
                Button { page = .dashboard } label: { Image(systemName: "chevron.left") }
                    .help("返回统计")
                Text(page == .machines ? "远程机器" : "偏好设置").font(.headline)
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
            .help(launcher.pinned ? "取消固定" : "固定窗口，拖动标题栏可移动")
            if page != .dashboard {
                Button(action: launcher.dismissPanel) { Image(systemName: "xmark").frame(width: 22, height: 26) }
                    .help("收起窗口")
            } else {
                Button {
                    launcher.updateLoginItem()
                    page = .preferences
                } label: { Image(systemName: "gearshape").frame(width: 22, height: 26) }
                .help("偏好设置")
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
                    if controls.showStandard { Button("打开原版 ChatGPT", action: launcher.openChatGPT) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.top, 12)
            }
            sourcePicker
            if let message = monitor.notificationError {
                Text(message).foregroundStyle(.orange).padding(.horizontal)
            }
            if let message = monitor.cacheError {
                Text(message).font(.callout).foregroundStyle(.orange).padding(.horizontal)
            }
            if let error = monitor.error, launcher.dashboardHostId != nil {
                remoteNotice(error)
            } else if let error = monitor.error {
                VStack(spacing: 10) {
                    Text(error).foregroundStyle(.secondary)
                    Button("重新读取", action: monitor.retry)
                }.padding()
            }
            if let snapshot = monitor.snapshot {
                UsageView(snapshot: snapshot, days: $monitor.days, refresh: monitor.refresh,
                          remote: launcher.dashboardHostId != nil)
            } else if monitor.error == nil {
                ProgressView("正在读取用量…").controlSize(.small).padding(.vertical, 60)
            } else if dashboardMachine?.canRead == true {
                VStack(spacing: 12) {
                    UsagePeriodPicker(days: $monitor.days)
                    Label("此时段暂无离线统计", systemImage: "clock.arrow.circlepath")
                        .font(.headline)
                    Text("成功读取后会在本机保存汇总，可切换时段查看已有记录。")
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
                Label(target?.statusLabel ?? "远程统计不可用", systemImage: target?.statusIcon ?? "exclamationmark.triangle")
                    .font(.headline)
                    .foregroundStyle(color)
                Spacer()
                if let last = target?.lastConnection {
                    Text("上次连接 " + last).font(.caption).foregroundStyle(.secondary)
                }
            }
            Text(verbatim: error).font(.callout).fixedSize(horizontal: false, vertical: true)
            HStack {
                if let target {
                    if target.status == .busy {
                        ProgressView().controlSize(.small)
                    } else if target.isDisabled && target.canRead {
                        Button("恢复使用") { launcher.toggleRemoteAccess(target) }
                    } else if target.status == .deployment {
                        Button("重新部署…") { launcher.confirmAuthorization(target) }
                    } else if target.canRead {
                        Button(target.canReconnect ? "重新连接" : "重新读取", action: monitor.retry)
                            .buttonStyle(.borderedProminent)
                    } else if target.canAuthorize {
                        Button("授权并安装…") { launcher.confirmAuthorization(target) }
                    }
                }
                Button("切换本机") { launcher.source = .local }
                Button("管理机器") { page = .machines }
            }
            .controlSize(.small)
            if let savedAt = monitor.cachedAt {
                Divider()
                Label("离线缓存 · " + savedAt.formatted(date: .abbreviated, time: .shortened),
                      systemImage: "clock.arrow.circlepath")
                    .font(.caption).foregroundStyle(.secondary)
                Text("统计时段以缓存时间为准，不显示实时额度，也不会触发提醒。")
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
        let name = current?.sourceLabel ?? (launcher.currentHostId == nil ? "本机" : "远程机器")
        let currentLabel = launcher.controls.resolvingSource ? "正在识别" : name
        return Picker("统计来源", selection: $launcher.source) {
            Text("跟随会话 · " + currentLabel).tag(DashboardSource.current)
            Text("本机").tag(DashboardSource.local)
            ForEach(launcher.machines.filter(\.canRead)) { machine in
                Text(verbatim: machine.sourceLabel).tag(DashboardSource.remote(machine.id))
            }
            if case let .remote(id) = launcher.source, dashboardMachine?.canRead != true {
                Text(verbatim: dashboardMachine?.sourceLabel ?? "远程机器 · 不可用").tag(DashboardSource.remote(id))
            }
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .padding(.top, 12)
    }

    private var footer: some View {
        HStack {
            if let primary = launcher.controls.primary {
                Button(action: launcher.openClient) { Label(primary, systemImage: "arrow.up.forward.app") }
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
    var sourceLabel: String { alias + " · " + statusLabel }
}
