import Foundation

struct UsageBucket: Decodable, Sendable, Equatable {
    let at: Int
    let input: Int
    let output: Int
    let cached: Int?
    let utcOffsetSeconds: Int?
}

struct UsageModel: Decodable, Sendable, Equatable {
    let name: String
    let tokens: Int
}

struct QuotaPoint: Decodable, Sendable, Equatable {
    let atMs: Int
    var at: Int { atMs / 1_000 }
    let remaining: Double
}

struct QuotaWindow: Decodable, Sendable, Equatable {
    let minutes: Int
    let at: Int
    let resetsAt: Int?
    let remaining: Double
    let samples: [QuotaPoint]

    func title(in language: AppLanguage) -> String {
        if minutes == 7 * 24 * 60 { return language.text("每周", "Weekly") }
        if minutes.isMultiple(of: 60) { return language.text("\(minutes / 60) 小时", "\(minutes / 60)h") }
        return language.text("\(minutes) 分钟", "\(minutes) min")
    }

    func isStale(at now: Date) -> Bool {
        guard let resetsAt else { return true }
        let timestamp = Int(now.timeIntervalSince1970)
        let freshnessLimit = 30 * 60
        return at > timestamp || timestamp - at >= freshnessLimit || resetsAt <= timestamp
    }
}

struct UsageSnapshot: Decodable, Sendable, Equatable {
    let buckets: [UsageBucket]
    let models: [UsageModel]
    let sessions: Int
    let input: Int
    let output: Int
    let cacheInput: Int
    let cached: Int
    let speed: Double?
    let quotas: [QuotaWindow]
    let source: String
    let account: String?
    let skipped: Int
    var requests: Int?
    var cacheError: String?
}
