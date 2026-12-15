import Foundation

@main
struct QuotaAlertTests {
    static func main() {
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
    }
}
