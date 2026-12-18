import Foundation

@main
struct QuotaAlertTests {
    private static func checkLanguagePreferences() throws {
        let legacy = Data(#"{"context":false,"session":true,"quota":true,"theme":"dark","refreshSeconds":15}"#.utf8)
        let decoder = JSONDecoder()
        var settings = try decoder.decode(ComposerSettings.self, from: legacy)
        precondition(settings.selectedLanguage == .chinese)
        settings.selectedLanguage = .english
        let saved = try JSONEncoder().encode(settings)
        let restored = try decoder.decode(ComposerSettings.self, from: saved)
        precondition(restored.language == "en")
        precondition(!restored.context && restored.session && restored.quota)
        precondition(restored.theme == "dark" && restored.refreshSeconds == 15)
        precondition(restored.coreMessages == nil)
        print("Legacy preferences and language persistence passed")
    }

    @MainActor
    static func main() async throws {
        try checkLanguagePreferences()
        let now = Date()
        let current = Int(now.timeIntervalSince1970)
        let hour = 3600
        var settings = ReminderSettings()
        func alerts(account: String? = "one", source: String = "current", age: Int = 0,
                    resetIn: Int? = 3600, remaining: Double = 20) -> [QuotaAlert] {
            let window = QuotaWindow(minutes: 300, at: current - age,
                                     resetsAt: resetIn.map { current + $0 }, remaining: remaining, samples: [])
            let snapshot = UsageSnapshot(buckets: [], models: [], sessions: 1, input: 0, output: 0,
                                         cacheInput: 0, cached: 0, speed: nil, quotas: [window],
                                         source: source, account: account, skipped: 0)
            return QuotaAlert.eligible(in: snapshot, settings: settings, now: now)
        }

        precondition(alerts().isEmpty)
        settings.enabled = true
        precondition(!settings.notifications)
        precondition(alerts(account: nil).isEmpty)
        precondition(alerts(source: "local").isEmpty)
        precondition(alerts(source: "offline").isEmpty)
        precondition(alerts(age: 30 * 60).isEmpty)
        precondition(alerts(age: -1).isEmpty)
        precondition(alerts(resetIn: nil).isEmpty)
        precondition(alerts(resetIn: 0).isEmpty)
        precondition(alerts(remaining: 21).isEmpty)
        precondition(alerts().count == 1)
        settings.threshold = 10
        precondition(alerts().isEmpty)

        let suite = "test.pulse." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = alerts(remaining: 10).first!
        precondition(first.reserveNotification(in: defaults, now: now))
        let subsequent = alerts(remaining: 5).first!
        precondition(!subsequent.reserveNotification(in: UserDefaults(suiteName: suite)!, now: now))
        first.releaseFailedNotification(in: defaults)
        precondition(subsequent.reserveNotification(in: defaults, now: now))
        precondition(!first.reserveNotification(in: defaults, now: now))
        let anotherAccount = alerts(account: "two", remaining: 10).first!
        precondition(anotherAccount.reserveNotification(in: defaults, now: now))
        let nextCycle = alerts(resetIn: 6 * hour, remaining: 0).first!
        precondition(nextCycle.reserveNotification(in: defaults, now: now))
        precondition(!first.reserveNotification(in: defaults, now: now))
        print("Quota reminder eligibility and per-cycle notification checks passed")
        try await verifyMachineSwitch()
        await verifyOfflineHistory(now: current)
    }

    @MainActor
    private static func verifyMachineSwitch() async throws {
        let first = "first-remote"
        let second = "second-remote"
        var oldQuery: CheckedContinuation<Void, Never>?
        var requests: [String] = []
        let monitor = UsageMonitor(readRemote: { host, _, thread, retry in
            precondition(!retry)
            requests.append(host)
            if host == first {
                precondition(thread == "active")
                await withCheckedContinuation { oldQuery = $0 }
            } else {
                precondition(thread == nil)
            }
            return UsageSnapshot(buckets: [], models: [], sessions: 1, input: 0, output: 0,
                                 cacheInput: 0, cached: 0, speed: nil, quotas: [],
                                 source: "none", account: host, skipped: 0)
        }, updateIndicator: { _ in })

        func select(_ host: String, blocked: String? = nil) {
            monitor.configure(visible: true, thread: host == first ? "active" : nil,
                              refreshSeconds: 60, reminders: ReminderSettings(),
                              hostId: host, blockedReason: blocked)
        }
        select(first)
        let deadline = ContinuousClock.now + .seconds(5)
        while oldQuery == nil {
            precondition(ContinuousClock.now < deadline, "Remote history did not start")
            await Task.yield()
        }
        select(second)
        oldQuery?.resume()
        while monitor.loading {
            precondition(ContinuousClock.now < deadline, "Remote history did not finish")
            await Task.yield()
        }
        precondition(monitor.snapshot?.account == second)
        precondition(requests == [first, second])
        let denied = "未授权"
        select(second, blocked: denied)
        precondition(monitor.snapshot == nil && monitor.error == denied)
        monitor.retry()
        precondition(!monitor.loading && requests == [first, second])
        monitor.configure(visible: false, thread: nil, refreshSeconds: 60, reminders: ReminderSettings(),
                          hostId: second, blockedReason: denied)
        print("Stale remote history and revocation checks passed")
    }

    @MainActor
    private static func verifyOfflineHistory(now: Int) async {
        let host = "remote"
        let savedAt = now - 3600
        let offline = UsageSnapshot(buckets: [], models: [], sessions: 1, input: 2500, output: 500,
                                    cacheInput: 2500, cached: 1500, speed: nil, quotas: [],
                                    source: "offline", account: nil, skipped: 0)
        let quota = QuotaWindow(minutes: 300, at: now, resetsAt: now + 3600, remaining: 5, samples: [])
        let live = UsageSnapshot(buckets: [], models: [], sessions: 1, input: 3000, output: 750,
                                 cacheInput: 3000, cached: 1500, speed: nil, quotas: [quota],
                                 source: "current", account: "test", skipped: 0, cacheError: "缓存写入失败")
        let unavailable = HistoryError("连接被拒绝", snapshot: offline, cachedAt: savedAt)
        var indicator: Double?
        var previous: CheckedContinuation<Void, Never>?
        var retries = 0
        let monitor = UsageMonitor(readRemote: { id, days, _, retry in
            if id != host {
                await withCheckedContinuation { previous = $0 }
                return live
            }
            if days != 1 { throw HistoryError("连接超时", cacheError: "缓存读取失败") }
            if !retry { throw unavailable }
            retries += 1
            if retries == 1 { throw unavailable }
            return live
        }, updateIndicator: { indicator = $0 })

        let deadline = ContinuousClock.now + .seconds(5)
        func waitForResult() async {
            while monitor.loading {
                precondition(ContinuousClock.now < deadline, "Remote query did not complete")
                await Task.yield()
            }
        }
        func select(_ id: String, retry: Bool = false, invalidate: Bool = false, blocked: String? = nil) {
            monitor.configure(visible: true, thread: "active", refreshSeconds: 60,
                              reminders: ReminderSettings(enabled: true), hostId: id, blockedReason: blocked,
                              invalidateRemote: invalidate, retryRemote: retry)
        }
        select("previous")
        while previous == nil {
            precondition(ContinuousClock.now < deadline, "Previous query did not start")
            await Task.yield()
        }
        select(host, retry: true)
        previous?.resume()
        await waitForResult()
        precondition(retries == 1 && monitor.snapshot == offline && monitor.error == unavailable.error)
        precondition(monitor.cachedAt == Date(timeIntervalSince1970: TimeInterval(savedAt)))
        precondition(monitor.cacheError == nil && indicator == nil)

        monitor.retry()
        await waitForResult()
        precondition(retries == 2 && monitor.snapshot == live && indicator == quota.remaining)
        precondition(monitor.cachedAt == nil && monitor.error == nil && monitor.cacheError == live.cacheError)

        monitor.refresh()
        await waitForResult()
        precondition(monitor.snapshot == offline && indicator == nil && monitor.cacheError == nil)
        select(host, invalidate: true)
        precondition(monitor.snapshot == nil && monitor.cachedAt == nil)
        await waitForResult()
        precondition(monitor.snapshot == offline && monitor.cachedAt != nil && monitor.cacheError == nil)
        monitor.days = 7
        await waitForResult()
        precondition(monitor.snapshot == nil && monitor.cachedAt == nil && monitor.error == "连接超时")
        precondition(monitor.cacheError == "缓存读取失败")
        monitor.days = 1
        await waitForResult()
        precondition(monitor.snapshot == offline)
        select(host, blocked: "已撤销")
        precondition(monitor.snapshot == nil && monitor.cachedAt == nil && monitor.error == "已撤销")
        monitor.configure(visible: false, thread: nil, refreshSeconds: 60, reminders: ReminderSettings(),
                          hostId: host, blockedReason: nil)
        print("Offline cache, alert isolation, retry and source invalidation checks passed")
    }
}
