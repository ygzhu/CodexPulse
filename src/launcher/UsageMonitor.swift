import AppKit
import UserNotifications

struct ComposerSettings: Codable, Equatable {
    var context = true
    var session = true
    var quota = true
    var theme = "system"
    var refreshSeconds = 4
    var language: String?
    var coreMessages: [String: String]?

    var selectedLanguage: AppLanguage {
        get { language.flatMap(AppLanguage.init(rawValue:)) ?? .chinese }
        set { language = newValue.rawValue }
    }
}

struct ReminderSettings: Codable, Equatable {
    var enabled = false
    var threshold = 20
    var notifications = false
}

enum HistoryIssue: String {
    case unexpectedExit = "统计进程异常退出，请重试。"
    case disconnected = "增强服务已断开，请重新启动并启用增强。"
    case queryInProgress = "上次查询尚未结束。"
    case timeout = "远程用量查询超时，请检查连接。"
    case closed = "远程统计连接已关闭。"
    case missingResult = "未收到远程统计结果。"
    case machineListChanged = "机器列表已变化，请刷新后重新选择。"
    case needsApproval = "远程统计不可用，请在偏好设置中确认这台机器的授权。"

    var english: String {
        switch self {
        case .unexpectedExit: "Usage process exited unexpectedly. Try again."
        case .disconnected: "Service disconnected. Restart with enhancements."
        case .queryInProgress: "The previous query is still running."
        case .timeout: "Remote usage query timed out. Check your connection."
        case .closed: "Remote usage connection closed."
        case .missingResult: "No results received from the remote machine."
        case .machineListChanged: "Machine list changed. Refresh and select the machine again."
        case .needsApproval: "Remote usage unavailable. Check access for this machine in Preferences."
        }
    }
}

struct HistoryError: Decodable, LocalizedError {
    let error: String
    let snapshot: UsageSnapshot?
    let cachedAt: Int?
    let cacheError: String?
    var errorDescription: String? { error }

    init(_ issue: HistoryIssue) { self.init(issue.rawValue) }

    init(_ message: String, snapshot: UsageSnapshot? = nil, cachedAt: Int? = nil, cacheError: String? = nil) {
        error = message
        self.snapshot = snapshot
        self.cachedAt = cachedAt
        self.cacheError = cacheError
    }
}

private struct UsageQuery: Encodable, Equatable, Sendable {
    let days: Int
    let thread: String?
    let hostId: String?

    func readLocalSnapshot() throws -> UsageSnapshot {
        try readPulseReport("history", query: self)
    }
}

func readPulseReport<Reply: Decodable>(_ command: String, query: some Encodable) throws -> Reply {
    let task = Process()
    let input = Pipe()
    let output = Pipe()
    task.executableURL = Bundle.main.resourceURL!.appendingPathComponent("bin/pulse-core")
    task.arguments = [command]
    task.standardInput = input
    task.standardOutput = output
    var line = try JSONEncoder().encode(query)
    line.append(0x0A)
    try input.fileHandleForWriting.write(contentsOf: line)
    try input.fileHandleForWriting.close()
    try task.run()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    task.waitUntilExit()
    let decoder = JSONDecoder()
    if let problem = try? decoder.decode(HistoryError.self, from: data) { throw problem }
    guard task.terminationStatus == 0 else {
        throw HistoryError(.unexpectedExit)
    }
    return try decoder.decode(Reply.self, from: data)
}

struct QuotaAlert {
    let account: String
    let window: QuotaWindow
    let reset: Int
    var key: String { "\(account)-\(window.minutes)-\(reset)" }
    private let storage = "notifiedQuotaResets"

    func reserveNotification(in defaults: UserDefaults, now: Date) -> Bool {
        var sent = defaults.dictionary(forKey: storage) as? [String: Int] ?? [:]
        guard sent[key] == nil else { return false }
        sent = sent.filter { $0.value > Int(now.timeIntervalSince1970) }
        sent[key] = reset
        defaults.set(sent, forKey: storage)
        return true
    }

    func releaseFailedNotification(in defaults: UserDefaults) {
        var sent = defaults.dictionary(forKey: storage) as? [String: Int] ?? [:]
        sent.removeValue(forKey: key)
        defaults.set(sent, forKey: storage)
    }

    static func eligible(in snapshot: UsageSnapshot, settings: ReminderSettings, now: Date) -> [QuotaAlert] {
        guard settings.enabled, snapshot.source == "current",
              let account = snapshot.account, !account.isEmpty else { return [] }
        return snapshot.quotas.compactMap { window in
            guard !window.isStale(at: now), let reset = window.resetsAt,
                  window.remaining <= Double(settings.threshold) else { return nil }
            return QuotaAlert(account: account, window: window, reset: reset)
        }
    }
}

@MainActor
final class UsageMonitor: ObservableObject {
    @Published private(set) var snapshot: UsageSnapshot?
    @Published private(set) var error: String?
    @Published private(set) var cachedAt: Date?
    @Published private(set) var cacheError: String?
    private var reading: Task<Void, Never>?
    private var retryWhenReady = false
    var loading: Bool { reading != nil }
    @Published var days = 1 {
        didSet {
            guard days != oldValue else { return }
            clearResult()
            refresh()
        }
    }

    private var timer: Timer?
    private var thread: String?
    private var reminders = ReminderSettings()
    var language: AppLanguage = .chinese
    private var hostId: String?
    private var blockedReason: String?
    private var query: UsageQuery { UsageQuery(days: days, thread: thread, hostId: hostId) }
    typealias RemoteHistory = @MainActor (
        _ hostId: String, _ days: Int, _ thread: String?, _ retry: Bool
    ) async throws -> UsageSnapshot
    private let readRemote: RemoteHistory
    private let updateIndicator: (Double?) -> Void
    @Published private(set) var notificationError: String?

    init(readRemote: @escaping RemoteHistory, updateIndicator: @escaping (Double?) -> Void) {
        self.readRemote = readRemote
        self.updateIndicator = updateIndicator
    }

    func configure(visible: Bool, thread: String?, refreshSeconds: Int, reminders: ReminderSettings,
                   hostId: String?, blockedReason: String?, invalidateRemote: Bool = false,
                   retryRemote: Bool = false) {
        let changed = thread != self.thread || hostId != self.hostId || blockedReason != self.blockedReason
        self.thread = thread
        self.hostId = hostId
        self.blockedReason = blockedReason
        self.reminders = reminders
        if notificationError != nil && (!reminders.enabled || !reminders.notifications) {
            notificationError = nil
        }
        let monitoring = reminders.enabled && thread != nil
        let interval = TimeInterval(visible ? refreshSeconds : max(refreshSeconds, 30))
        if !monitoring { updateIndicator(nil) }
        if !visible && !monitoring {
            timer?.invalidate()
            timer = nil
            clearResult()
            return
        }
        if timer?.timeInterval != interval {
            timer?.invalidate()
            timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if self.hostId != nil && self.error != nil { return }
                    self.refresh()
                }
            }
        }
        if changed || invalidateRemote { clearResult() }
        refresh(retry: retryRemote)
    }

    private func clearResult() {
        reading?.cancel()
        retryWhenReady = false
        snapshot = nil
        cachedAt = nil
        cacheError = nil
        error = nil
        notificationError = nil
        updateIndicator(nil)
    }

    func retry() {
        guard !loading else { return }
        refresh(retry: true)
    }

    func refresh() {
        refresh(retry: false)
    }

    private func refresh(retry: Bool) {
        guard timer != nil else { return }
        if let blockedReason {
            if error != blockedReason { error = blockedReason }
            return
        }
        if loading {
            // The previous source may still be unwinding its cancelled request.
            if retry {
                retryWhenReady = true
                reading?.cancel()
            }
            return
        }
        retryWhenReady = false
        let requested = query
        reading = Task {
            let result: Result<UsageSnapshot, Error>
            do {
                try Task.checkCancellation()
                if let source = requested.hostId {
                    result = .success(try await readRemote(source, requested.days, requested.thread, retry))
                } else {
                    result = .success(try await Task.detached(priority: .utility) {
                        try requested.readLocalSnapshot()
                    }.value)
                }
            } catch {
                result = .failure(error)
            }
            reading = nil
            guard timer != nil else { return }
            guard !Task.isCancelled, query == requested else {
                refresh(retry: retryWhenReady)
                return
            }
            switch result {
            case .success(let data):
                if snapshot != data { snapshot = data }
                if error != nil { error = nil }
                if cachedAt != nil { cachedAt = nil }
                if cacheError != data.cacheError { cacheError = data.cacheError }
                evaluateAlerts(data)
            case .failure(let problem):
                let failure = problem as? HistoryError
                error = problem.localizedDescription
                cacheError = failure?.cacheError
                if let savedAt = failure?.cachedAt, let cached = failure?.snapshot, cached.source == "offline" {
                    snapshot = cached
                    cachedAt = Date(timeIntervalSince1970: TimeInterval(savedAt))
                } else {
                    snapshot = nil
                    cachedAt = nil
                }
                notificationError = nil
                updateIndicator(nil)
            }
        }
    }

    private func evaluateAlerts(_ data: UsageSnapshot) {
        guard thread != nil else { return }
        let now = Date()
        let alerts = QuotaAlert.eligible(in: data, settings: reminders, now: now)
        updateIndicator(alerts.map { $0.window.remaining }.min())
        guard reminders.notifications, !alerts.isEmpty else {
            if notificationError != nil { notificationError = nil }
            return
        }
        for alert in alerts where alert.reserveNotification(in: .standard, now: now) {
            let content = UNMutableNotificationContent()
            content.title = language.text("Codex Pulse · 额度提醒", "Codex Pulse · Quota alert")
            let share = (alert.window.remaining / 100).formatted(.percent.precision(.fractionLength(0...1)))
            let period = alert.window.title(in: language)
            content.body = language.text("当前会话记录的\(period)额度剩余 \(share)。",
                                         "\(period) quota remaining in this conversation · \(share)")
            let request = UNNotificationRequest(identifier: alert.key, content: content, trigger: nil)
            Task {
                do {
                    try await UNUserNotificationCenter.current().add(request)
                    notificationError = nil
                } catch {
                    alert.releaseFailedNotification(in: .standard)
                    if reminders.enabled && reminders.notifications && snapshot?.account == alert.account {
                        notificationError = error.localizedDescription
                    }
                }
            }
        }
    }
}
