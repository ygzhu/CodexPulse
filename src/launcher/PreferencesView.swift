import SwiftUI
import ServiceManagement

struct PreferencesView: View {
    @ObservedObject var launcher: Launcher

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            group("软件更新") {
                UpdatePreferences(updater: launcher.updater, launcher: launcher)
            }
            group("通用") {
                option("登录时启动 Codex Pulse", isOn: Binding(
                    get: { launcher.loginStatus == .enabled || launcher.loginStatus == .requiresApproval },
                    set: { _ in launcher.toggleLogin() }
                ))
                if launcher.loginStatus == .requiresApproval {
                    Button("在系统设置中批准登录项…", action: launcher.openLoginSettings)
                }
                setting("数据刷新间隔") {
                    Picker("数据刷新间隔", selection: $launcher.composer.refreshSeconds) {
                        ForEach([4, 15, 30, 60], id: \.self) { seconds in Text("\(seconds) 秒").tag(seconds) }
                    }.labelsHidden().frame(width: 104)
                }
                setting("外观") {
                    Picker("外观", selection: $launcher.composer.theme) {
                        Text("跟随系统").tag("system")
                        Text("浅色").tag("light")
                        Text("深色").tag("dark")
                    }.labelsHidden().frame(width: 104)
                }
            }
            group("输入框显示") {
                option("上下文圆环", isOn: $launcher.composer.context)
                option("速度仪表盘", isOn: $launcher.composer.session)
                option("账号额度", isOn: $launcher.composer.quota)
            }
            group("远程机器") {
                RemotePreferences(launcher: launcher)
            }
            group("额度提醒") {
                option("低额度时突出显示菜单栏图标", isOn: $launcher.reminders.enabled)
                if launcher.reminders.enabled {
                    setting("剩余额度阈值") {
                        Picker("剩余额度阈值", selection: $launcher.reminders.threshold) {
                            ForEach([5, 10, 15, 20, 25, 30, 40, 50], id: \.self) { percent in Text("\(percent)%").tag(percent) }
                        }.labelsHidden().frame(width: 104)
                    }
                    option("发送 macOS 通知", isOn: Binding(
                        get: { launcher.reminders.notifications },
                        set: launcher.setNotifications
                    ))
                    if let note = launcher.permissionNote { Text(note).font(.caption).foregroundStyle(.orange) }
                }
                Text("仅使用当前会话 30 分钟内、归属明确且未重置的额度记录。每个额度周期最多通知一次。")
                    .fixedSize(horizontal: false, vertical: true)
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
                Text("Codex Pulse  v" + version).foregroundStyle(.secondary)
                Spacer()
                Link("GitHub 仓库 ↗", destination: URL(string: "https://github.com/ygzhu/CodexPulse")!)
            }.font(.callout)
        }
        .toggleStyle(.switch)
        .controlSize(.small)
        .padding(16)
    }

    private func setting<Content: View>(_ title: String, @ViewBuilder control: () -> Content) -> some View {
        HStack {
            Text(title)
            Spacer()
            control()
        }
    }

    private func option(_ label: String, isOn: Binding<Bool>) -> some View {
        setting(label) { Toggle(label, isOn: isOn).labelsHidden() }
    }

    private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.headline)
            VStack(alignment: .leading, spacing: 11, content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        }
    }
}

struct RemotePreferences: View {
    @ObservedObject var launcher: Launcher
    @State private var selectedId: String?

    private var selected: RemoteMachine? {
        selectedId.flatMap(launcher.machine)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Picker("SSH 主机", selection: Binding(
                    get: { selected?.id },
                    set: { selectedId = $0 }
                )) {
                    Text("选择一台机器").tag(String?.none)
                    ForEach(launcher.machines) { machine in
                        Text(verbatim: machine.alias).tag(Optional(machine.id))
                    }
                }
                Button(action: launcher.refreshMachines) { Image(systemName: "arrow.clockwise") }
                    .help("刷新远程机器列表")
            }
            if let error = launcher.machineError {
                Text(error).font(.callout).foregroundStyle(.orange)
            }
            if let machine = selected {
                HStack {
                    Label(machine.statusLabel, systemImage: machine.statusIcon)
                        .foregroundStyle(machine.statusColor)
                        .fontWeight(.medium)
                    if machine.status == .busy { ProgressView().controlSize(.mini) }
                    Spacer()
                    if let last = machine.lastConnection {
                        Text("上次连接 " + last).font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let message = machine.message {
                    Text(verbatim: message)
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if machine.canRead && !machine.isDisabled {
                    Toggle("允许自动更新远程组件", isOn: Binding(
                        get: { machine.autoUpdate },
                        set: { launcher.setAutoUpdate($0, target: machine) }
                    ))
                    .disabled(machine.status == .busy)
                }
                HStack {
                    if machine.canRead {
                        if !machine.isDisabled && machine.status != .busy {
                            Button("测试连接") { launcher.testConnection(machine) }
                        }
                        Button(machine.isDisabled ? "恢复使用" : "暂时停用") {
                            launcher.toggleRemoteAccess(machine)
                        }
                    }
                    if machine.canAuthorize {
                        Button(machine.canRead ? "重新部署…" : "授权并安装…") {
                            launcher.confirmAuthorization(machine)
                        }
                    }
                }
                if machine.authorized || machine.status == .busy {
                    Divider()
                    HStack {
                        Button("忘记此机器…") { launcher.confirmForget(machine) }
                        if machine.canRead && !machine.isDisabled && machine.status != .busy {
                            Button("撤销并卸载…") { launcher.confirmUninstall(machine) }
                        }
                    }
                    Text("停用会保留本机授权和离线统计。忘记会将两者清除，无需 SSH 连接。")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if launcher.machineError == nil {
                Text(launcher.machines.isEmpty
                     ? "请从 Codex Pulse 启动客户端，并在 Codex 中配置 SSH 机器。"
                     : "选择一台机器，确认后才会安装统计组件。")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear {
            selectedId = launcher.dashboardHostId ?? launcher.currentHostId
            launcher.refreshMachines()
        }
    }
}

extension RemoteMachine {
    var canReconnect: Bool {
        canRead && !isDisabled && (status == .offline || status == .auth || status == .error)
    }

    var lastConnection: String? {
        guard let lastConnectedAt else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(lastConnectedAt))
            .formatted(.dateTime.month(.twoDigits).day(.twoDigits).hour().minute().locale(Locale(identifier: "zh_CN")))
    }

    var statusLabel: String {
        if removed == true { return "已移除" }
        switch status {
        case .ready: return "在线"
        case .idle: return "空闲"
        case .busy: return "正在处理"
        case .denied: return "未授权"
        case .error: return "连接异常"
        case .changed: return "身份变化"
        case .deployment: return "待部署"
        case .offline: return "离线"
        case .auth: return "需重新认证"
        case .disabled: return "已停用"
        }
    }

    var statusColor: Color {
        if removed == true { return .secondary }
        switch status {
        case .ready: return .green
        case .changed: return .red
        case .offline, .error, .auth, .deployment: return .orange
        default: return .secondary
        }
    }

    var statusIcon: String {
        if removed == true { return "minus.circle" }
        switch status {
        case .ready: return "checkmark.circle.fill"
        case .idle: return "moon"
        case .busy: return "clock"
        case .denied, .auth: return "lock"
        case .changed: return "exclamationmark.shield"
        case .disabled: return "pause.circle"
        case .deployment: return "arrow.down.circle"
        case .offline: return "network.slash"
        case .error: return "exclamationmark.triangle"
        }
    }
}
