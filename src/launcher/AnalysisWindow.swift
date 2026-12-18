import AppKit
import SwiftUI

@MainActor
final class AnalysisWindow: NSWindowController, NSWindowDelegate {
    private weak var launcher: Launcher?

    init(launcher: Launcher) {
        let frame = NSRect(x: 0, y: 0, width: 1050, height: 748)
        let window = NSWindow(contentRect: frame,
                              styleMask: [.titled, .resizable, .closable, .miniaturizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.title = "Codex Pulse"
        window.minSize = NSSize(width: 922, height: 560)
        window.isMovableByWindowBackground = true
        window.contentView = NSHostingView(rootView: AnalysisView(launcher: launcher))
        window.center()
        window.setFrameAutosaveName("PulseAnalysis")
        self.launcher = launcher
        super.init(window: window)
        window.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func present() {
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        window?.contentView = nil
        launcher?.analysisClosed()
    }
}

private extension AnalysisPage {
    var icon: String {
        switch self {
        case .overview: "square.grid.2x2"
        case .projects: "folder"
        case .models: "square.3.layers.3d"
        case .activity: "calendar"
        }
    }

    func title(_ language: AppLanguage) -> String {
        switch self {
        case .overview: language.text("用量总览", "Overview")
        case .projects: language.text("项目分析", "Projects")
        case .models: language.text("模型分析", "Models")
        case .activity: language.text("使用热力图", "Activity")
        }
    }
}

private enum AnalysisSource: Hashable {
    case all
    case machine(String)
}

private struct AnalysisSelection: Equatable {
    let source: AnalysisSource
    let targets: [String: String]
    let period: AnalysisPeriod
    let activity: Bool
    let from: Date
    let through: Date
    let revision: Int
}

private struct LoadedAnalysis {
    let selection: AnalysisSelection
    let interval: AnalysisInterval
    let report: AnalysisReport
}

struct AnalysisView: View {
    @ObservedObject var launcher: Launcher
    @State private var page = AnalysisPage.overview
    @State private var source = AnalysisSource.machine("")
    @State private var period = AnalysisPeriod.week
    @State private var from = Calendar.current.date(byAdding: .day, value: -6, to: Date()) ?? Date()
    @State private var through = Date()
    @State private var revision = 0
    @State private var loaded: LoadedAnalysis?
    @State private var problem: AppMessage?

    private var language: AppLanguage { launcher.language }

    private var hosts: [RemoteMachine] {
        launcher.machines.filter(\.authorized)
    }

    private var sourceNames: [String: String] {
        var names = ["": language.text("本机", "This Mac")]
        for host in hosts { names[host.id] = host.alias }
        return names
    }

    private var selection: AnalysisSelection {
        var targets: [String: String] = [:]
        if source == .all || source == .machine("") { targets[""] = "" }
        for machine in hosts where machine.canRead && !machine.isDisabled {
            // Keep busy readers selected during their own SSH handshake.
            guard [.ready, .idle, .busy].contains(machine.status) else { continue }
            if source == .all || source == .machine(machine.id) {
                targets[machine.id] = machine.alias
            }
        }
        return AnalysisSelection(source: source, targets: targets, period: period,
                                 activity: page == .activity, from: from, through: through,
                                 revision: revision)
    }

    private var active: LoadedAnalysis? {
        guard let loaded, loaded.selection == selection else { return nil }
        return loaded
    }

    private var problemDescription: String? {
        guard selection.targets.isEmpty, case let .machine(id) = source else {
            return problem?.text(in: language)
        }
        guard let host = hosts.first(where: { $0.id == id }) else {
            return language.text("统计来源已移除，请重新选择。", "The source was removed. Choose another machine.")
        }
        var details = [host.statusLabel(in: language)]
        if let message = host.message, !message.isEmpty {
            details.append(language.historyMessage(message))
        }
        details.append(language.text("请在菜单栏管理机器。离线缓存不计入分析。",
                                     "Manage the machine in the menu bar. Offline summaries are excluded."))
        return details.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                heading
                if let active {
                    ScrollView {
                        AnalysisContent(page: page, report: active.report, boundaries: active.interval.boundaries,
                                        language: language, sourceNames: sourceNames, selectPage: { page = $0 })
                            .padding(.horizontal, 22)
                            .padding(.bottom, 12)
                    }
                    .id(page)
                    status(active)
                } else if let problemDescription {
                    ContentUnavailableView {
                        Label(language.text("无法显示用量", "Usage unavailable"), systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(problemDescription)
                    } actions: {
                        if !selection.targets.isEmpty {
                            Button(language.text("刷新", "Refresh")) { revision += 1 }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ProgressView(language.text("正在汇总统计…", "Loading usage…"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .ignoresSafeArea(.container, edges: .top)
        .environment(\.locale, language.locale)
        .environment(\.pulseLanguage, language)
        .task(id: selection) { await refresh(selection) }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "waveform.path.ecg")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(.blue.gradient, in: RoundedRectangle(cornerRadius: 9))
                Text("Codex Pulse").font(.system(size: 16, weight: .semibold))
            }.padding(.leading, 8).padding(.top, 48).padding(.bottom, 23)
            ForEach(AnalysisPage.allCases, id: \.self) { item in
                sidebarButton(item.title(language), icon: item.icon, selected: page == item) {
                    page = item
                }
            }
            Text(language.text("统计来源", "Sources"))
                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                .padding(.top, 24).padding(.leading, 10).padding(.bottom, 7)
            ScrollView {
                VStack(spacing: 0) {
                    sidebarButton(language.text("全部机器", "All machines"), icon: "desktopcomputer",
                                  selected: source == .all) { source = .all }
                        .help(language.text("按需连接已授权且可用的机器", "Connect to available, authorized machines on demand"))
                    sidebarButton(language.text("本机", "This Mac"), icon: "laptopcomputer",
                                  selected: source == .machine(""), color: .green) { source = .machine("") }
                    ForEach(hosts) { host in
                        sidebarButton(host.alias, icon: "server.rack", selected: source == .machine(host.id),
                                      color: host.statusColor) { source = .machine(host.id) }
                        .help(host.alias + " · " + host.statusLabel(in: language))
                    }
                }
            }
            Button {
                launcher.composer.selectedLanguage = language == .english ? .chinese : .english
            } label: {
                Label(language.text("English", "简体中文"), systemImage: "globe")
            }
            .buttonStyle(.plain).padding(10)
            Divider()
            Text("Codex Pulse  v" + launcher.updater.currentVersion)
                .font(.caption).foregroundStyle(.secondary).padding(10)
        }
        .padding(.horizontal, 12).padding(.bottom, 5)
        .frame(width: 190)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.75))
    }

    private func sidebarButton(_ text: String, icon: String, selected: Bool, color: Color? = nil,
                               perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            HStack(spacing: 9) {
                Image(systemName: icon).frame(width: 18)
                    .foregroundStyle(color == nil || selected ? Color.accentColor : .secondary)
                Text(verbatim: text).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 2)
                if let color { Circle().fill(color).frame(width: 7, height: 7) }
            }
            .font(.system(size: 13, weight: selected ? .semibold : .regular))
            .foregroundStyle(selected ? Color.accentColor : .primary)
            .padding(.horizontal, 9).frame(height: 34).contentShape(Rectangle())
            .background(Color.accentColor.opacity(selected ? 0.14 : 0), in: RoundedRectangle(cornerRadius: 8))
        }.buttonStyle(.plain).padding(.bottom, 2)
    }

    private var sourceLabel: String {
        switch source {
        case .all: language.text("全部机器", "All machines")
        case .machine(let id): sourceNames[id] ?? language.text("已移除", "Removed")
        }
    }

    private var dateLabel: String {
        guard let interval = active?.interval else { return sourceLabel }
        let start = Date(timeIntervalSince1970: TimeInterval(interval.start))
        let last = Date(timeIntervalSince1970: TimeInterval(interval.end - 1))
        var format = Date.FormatStyle().locale(language.locale).month().day()
        if !Calendar.current.isDate(start, equalTo: last, toGranularity: .year) {
            format = format.year()
        }
        let date = Calendar.current.isDate(start, inSameDayAs: last) ? last.formatted(format)
            : start.formatted(format) + " – " + last.formatted(format)
        return sourceLabel + "   ·   " + date + "   ·   " + TimeZone.current.identifier
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(page.title(language)).font(.system(size: 22, weight: .semibold))
                    Text(verbatim: dateLabel).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle).help(dateLabel)
                }
                Spacer(minLength: 0)
                if page == .activity {
                    Text(language.text("近 52 周", "Last 52 weeks")).foregroundStyle(.secondary)
                } else {
                    Picker(language.text("时段", "Period"), selection: $period) {
                        Text(language.text("今日", "Today")).tag(AnalysisPeriod.today)
                        Text(language.text("近 7 天", "7 days")).tag(AnalysisPeriod.week)
                        Text(language.text("近 30 天", "30 days")).tag(AnalysisPeriod.month)
                        Text(language.text("自定义", "Custom")).tag(AnalysisPeriod.custom)
                    }.pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                Button { revision += 1 } label: { Image(systemName: "arrow.clockwise") }
                    .help(language.text("刷新", "Refresh")).keyboardShortcut("r")
            }
            if period == .custom && page != .activity {
                HStack {
                    DatePicker(language.text("起始", "From"), selection: $from, in: ...Date(), displayedComponents: .date)
                    DatePicker(language.text("结束", "Through"), selection: $through, in: ...Date(), displayedComponents: .date)
                    Text(language.text("最多 366 天", "Up to 366 days")).font(.caption).foregroundStyle(.secondary)
                }.fixedSize()
            }
        }.padding(.top, 22).padding(.horizontal, 22).padding(.bottom, 15)
    }

    private func status(_ data: LoadedAnalysis) -> some View {
        let report = data.report
        let omitted = source == .all ? sourceNames.keys.filter { !report.included.contains($0) } : []
        let count = report.included.count
        let included = count == 1 ? "1 source included" : "\(count) sources included"
        return HStack(spacing: 12) {
            Label(language.text("已汇总 \(report.included.count) 台机器", included),
                  systemImage: "checkmark.circle.fill")
                .foregroundStyle(.secondary, .green)
            if !omitted.isEmpty {
                Label(language.text("\(omitted.count) 台未计入", "\(omitted.count) excluded"), systemImage: "exclamationmark.circle")
                    .foregroundStyle(.orange)
                    .help(omitted.compactMap { sourceNames[$0] }.sorted().joined(separator: ", "))
            }
            if report.skipped + report.conflicts > 0 {
                Text(language.text("跳过 \(report.skipped) 份日志，\(report.conflicts) 个冲突",
                                   "Skipped logs: \(report.skipped) · Conflicts: \(report.conflicts)"))
                    .foregroundStyle(.orange)
            }
            if report.duplicates > 0 {
                Text(language.text("已排重 \(report.duplicates) 次请求", "Duplicates removed: \(report.duplicates)"))
            }
            Spacer()
            Text(language.text("统计截至 ", "Through ") + language.sampleTime(data.interval.end - 1))
        }
        .foregroundStyle(.secondary).font(.caption)
        .padding(.horizontal, 22).padding(.bottom, 14)
    }

    @MainActor private func refresh(_ selection: AnalysisSelection) async {
        loaded = nil
        problem = nil
        guard !selection.targets.isEmpty else { return }
        guard let interval = AnalysisInterval(period: selection.period, activity: selection.activity,
                                              from: selection.from, through: selection.through) else {
            problem = AppMessage("请选择起止日期有序且不超过 366 天的时段。", "Choose a valid range of up to 366 days.")
            return
        }
        do {
            let report = try await launcher.readAnalysis(interval, targets: selection.targets)
            try Task.checkCancellation()
            guard !report.included.isEmpty else {
                problem = AppMessage("所选机器上没有成功读取的统计来源。请检查索引或远程组件。",
                                     "No sources could be read. Check the index or the remote reader.")
                return
            }
            loaded = LoadedAnalysis(selection: selection, interval: interval, report: report)
        } catch {
            guard !Task.isCancelled else { return }
            let detail = (error as? HistoryError)?.error ?? error.localizedDescription
            problem = AppMessage("用量读取失败 · " + detail, "Could not load usage · " + AppLanguage.english.historyMessage(detail))
        }
    }
}
