import SwiftUI
import ServiceManagement

struct PreferencesView: View {
    @ObservedObject var launcher: Launcher
    private var language: AppLanguage { launcher.language }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            let languageLabel = "语言 / Language"
            setting(languageLabel) {
                Picker(languageLabel, selection: $launcher.composer.selectedLanguage) {
                    ForEach(AppLanguage.allCases, id: \.self) { option in
                        Text(verbatim: option.name).tag(option)
                    }
                }
                .labelsHidden()
                .frame(width: 120)
            }
            group(language.text("软件更新", "Software updates")) {
                UpdatePreferences(updater: launcher.updater, launcher: launcher)
            }
            group(language.text("通用", "General")) {
                option(language.text("登录时启动 Codex Pulse", "Open Codex Pulse at login"), isOn: Binding(
                    get: { launcher.loginStatus == .enabled || launcher.loginStatus == .requiresApproval },
                    set: { _ in launcher.toggleLogin() }
                ))
                if launcher.loginStatus == .requiresApproval {
                    Button(language.text("在系统设置中批准登录项…", "Approve in System Settings…"), action: launcher.openLoginSettings)
                }
                let intervalLabel = language.text("数据刷新间隔", "Refresh interval")
                setting(intervalLabel) {
                    Picker(intervalLabel, selection: $launcher.composer.refreshSeconds) {
                        ForEach([4, 15, 30, 60], id: \.self) { seconds in
                            Text(language.text("\(seconds) 秒", "\(seconds) sec")).tag(seconds)
                        }
                    }.labelsHidden().frame(width: 104)
                }
                let appearanceLabel = language.text("外观", "Appearance")
                setting(appearanceLabel) {
                    Picker(appearanceLabel, selection: $launcher.composer.theme) {
                        Text(language.text("跟随系统", "System")).tag("system")
                        Text(language.text("浅色", "Light")).tag("light")
                        Text(language.text("深色", "Dark")).tag("dark")
                    }.labelsHidden().frame(width: 104)
                }
            }
            group(language.text("输入框显示", "Composer icons")) {
                option(language.text("上下文圆环", "Context ring"), isOn: $launcher.composer.context)
                option(language.text("速度仪表盘", "Speed gauge"), isOn: $launcher.composer.session)
                option(language.text("账号额度", "Account quota"), isOn: $launcher.composer.quota)
            }
            group(language.text("远程机器", "Remote machines")) {
                RemotePreferences(launcher: launcher)
            }
            group(language.text("额度提醒", "Quota alerts")) {
                option(language.text(
                    "低额度时突出显示菜单栏图标",
                    "Highlight the menu bar icon when quota is low"
                ), isOn: $launcher.reminders.enabled)
                if launcher.reminders.enabled {
                    let thresholdLabel = language.text("剩余额度阈值", "Remaining quota threshold")
                    setting(thresholdLabel) {
                        Picker(thresholdLabel, selection: $launcher.reminders.threshold) {
                            ForEach([5, 10, 15, 20, 25, 30, 40, 50], id: \.self) { percent in Text("\(percent)%").tag(percent) }
                        }.labelsHidden().frame(width: 104)
                    }
                    option(language.text("发送 macOS 通知", "Send macOS notifications"), isOn: Binding(
                        get: { launcher.reminders.notifications },
                        set: launcher.setNotifications
                    ))
                    if let note = launcher.permissionNote {
                        Text(note.text(in: language)).font(.caption).foregroundStyle(.orange)
                    }
                }
                Text(language.text(
                    "仅使用当前会话 30 分钟内、归属明确且未重置的额度记录。每个额度周期最多通知一次。",
                    "Alerts use verified quota samples from this conversation within the last 30 minutes, before reset. At most one notification per quota period."
                ))
                    .fixedSize(horizontal: false, vertical: true)
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
                Text("Codex Pulse  v" + version).foregroundStyle(.secondary)
                Spacer()
                Link(language.text(
                    "GitHub 仓库 ↗",
                    "GitHub repository ↗"
                ), destination: URL(string: "https://github.com/ygzhu/CodexPulse")!)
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
    private var language: AppLanguage { launcher.language }
    @State private var selectedId: String?

    private var selected: RemoteMachine? {
        selectedId.flatMap(launcher.machine)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Picker(language.text("SSH 主机", "SSH host"), selection: Binding(
                    get: { selected?.id },
                    set: { selectedId = $0 }
                )) {
                    Text(language.text("选择一台机器", "Select a machine")).tag(String?.none)
                    ForEach(launcher.machines) { machine in
                        Text(verbatim: machine.alias).tag(Optional(machine.id))
                    }
                }
                Button(action: launcher.refreshMachines) { Image(systemName: "arrow.clockwise") }
                    .help(language.text("刷新远程机器列表", "Refresh remote machines"))
            }
            if let error = launcher.machineError {
                Text(language.historyMessage(error)).font(.callout).foregroundStyle(.orange)
            }
            if let machine = selected {
                HStack {
                    Label(machine.statusLabel(in: language), systemImage: machine.statusIcon)
                        .foregroundStyle(machine.statusColor)
                        .fontWeight(.medium)
                    if machine.status == .busy { ProgressView().controlSize(.mini) }
                    Spacer()
                    if let last = machine.lastConnection(in: language) {
                        Text(last).font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let message = machine.message {
                    Text(verbatim: language.historyMessage(message))
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if machine.canRead && !machine.isDisabled {
                    Toggle(language.text("允许自动更新远程组件", "Update remote component automatically"), isOn: Binding(
                        get: { machine.autoUpdate },
                        set: { launcher.setAutoUpdate($0, target: machine) }
                    ))
                    .disabled(machine.status == .busy)
                }
                HStack {
                    if machine.canRead {
                        if !machine.isDisabled && machine.status != .busy {
                            Button(language.text("测试连接", "Test connection")) { launcher.testConnection(machine) }
                        }
                        let label = machine.isDisabled
                            ? language.text("恢复使用", "Resume")
                            : language.text("暂时停用", "Pause")
                        Button(label) { launcher.toggleRemoteAccess(machine) }
                    }
                    if machine.canAuthorize {
                        let label = machine.canRead
                            ? language.text("重新部署…", "Redeploy…")
                            : language.text("授权并安装…", "Authorize and install…")
                        Button(label) { launcher.confirmAuthorization(machine) }
                    }
                }
                if machine.authorized || machine.status == .busy {
                    Divider()
                    HStack {
                        Button(language.text("忘记此机器…", "Forget machine…")) { launcher.confirmForget(machine) }
                        if machine.canRead && !machine.isDisabled && machine.status != .busy {
                            Button(language.text("撤销并卸载…", "Revoke and uninstall…")) { launcher.confirmUninstall(machine) }
                        }
                    }
                    Text(language.text(
                        "停用会保留本机授权和离线统计。忘记会将两者清除，无需 SSH 连接。",
                        "Pausing keeps local access and offline summaries. Forgetting removes both without connecting over SSH."
                    ))
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if launcher.machineError == nil {
                Text(launcher.machines.isEmpty
                     ? language.text(
                         "请从 Codex Pulse 启动客户端，并在 Codex 中配置 SSH 机器。",
                         "Start ChatGPT from Codex Pulse and configure SSH hosts in Codex."
                     )
                     : language.text("选择一台机器，确认后才会安装统计组件。", "Select a machine. Installation requires your confirmation."))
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

    func lastConnection(in language: AppLanguage) -> String? {
        guard let lastConnectedAt else { return nil }
        return language.text("上次连接 ", "Last connected ") + language.sampleTime(lastConnectedAt)
    }

    func statusLabel(in language: AppLanguage) -> String {
        if removed == true { return language.text("已移除", "Removed") }
        switch status {
        case .ready: return language.text("在线", "Online")
        case .idle: return language.text("空闲", "Idle")
        case .busy: return language.text("正在处理", "Working")
        case .denied: return language.text("未授权", "Not authorized")
        case .error: return language.text("连接异常", "Connection error")
        case .changed: return language.text("身份变化", "Identity changed")
        case .deployment: return language.text("待部署", "Needs deployment")
        case .offline: return language.text("离线", "Offline")
        case .auth: return language.text("需重新认证", "Sign-in required")
        case .disabled: return language.text("已停用", "Paused")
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
