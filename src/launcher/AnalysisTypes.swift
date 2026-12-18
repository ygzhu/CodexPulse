import Foundation

enum AnalysisPage: CaseIterable {
    case overview, projects, models, activity
}

struct AnalysisTotals: Decodable, Sendable, Equatable {
    let input, output, cacheInput, cached, sessions, requests, samples, ttftSamples: Int
    let speed, ttftMs: Double?

    var tokens: Int { input + output }
    var hitRate: Double? {
        guard cacheInput > 0 else { return nil }
        return Double(cached) / Double(cacheInput) * 100
    }
}

struct AnalysisBucket: Decodable, Sendable, Identifiable {
    let at: Int
    let totals: AnalysisTotals
    let model: String?
    var id: Int { at }
}

struct AnalysisModel: Decodable, Sendable, Identifiable {
    let name: String
    let totals: AnalysisTotals
    var id: String { name }
}

struct AnalysisProject: Decodable, Sendable, Identifiable {
    let id, source: String
    let name: String?
    let totals: AnalysisTotals
    let buckets: [AnalysisBucket]
    let models: [AnalysisModel]
}

struct AnalysisReport: Decodable, Sendable {
    let current, previous: AnalysisTotals
    let buckets: [AnalysisBucket]
    let models: [AnalysisModel]
    let projects: [AnalysisProject]
    let included: [String]
    let skipped, conflicts, duplicates: Int
}

enum AnalysisPeriod: CaseIterable {
    case today, week, month, custom
}

// All machines use the Mac's date boundaries. Endpoints are exclusive, even
// when local clocks repeat an hour or a calendar day is not 24 hours long.
struct AnalysisInterval: Encodable, Sendable {
    let previousStart: Int
    let previousEnd: Int
    let start: Int
    let end: Int
    let boundaries: [Int]
    let salt: String

    static let activityDays = 52 * 7
    static let maximumDays = 366

    init?(period: AnalysisPeriod, activity: Bool, from: Date, through: Date,
          now: Date = Date(), calendar: Calendar = Calendar(identifier: .gregorian)) {
        let today = calendar.startOfDay(for: now)
        let last = period == .custom && !activity ? calendar.startOfDay(for: through) : today
        let first: Date
        if activity {
            guard let date = calendar.date(byAdding: .day, value: 1 - Self.activityDays, to: today) else { return nil }
            first = date
        } else if period == .custom {
            first = calendar.startOfDay(for: from)
        } else {
            let days: Int
            switch period {
            case .today: days = 1
            case .week: days = 7
            case .month: days = 30
            case .custom: return nil
            }
            guard let date = calendar.date(byAdding: .day, value: 1 - days, to: today) else { return nil }
            first = date
        }
        guard first <= last, last <= today,
              let afterLast = calendar.date(byAdding: .day, value: 1, to: last),
              let days = calendar.dateComponents([.day], from: first, to: afterLast).day,
              (1...Self.maximumDays).contains(days),
              let prior = calendar.date(byAdding: .day, value: -days, to: first) else { return nil }
        let cutoff = min(afterLast, Date(timeIntervalSince1970: floor(now.timeIntervalSince1970) + 1))
        guard let comparisonEnd = calendar.date(byAdding: .day, value: -days, to: cutoff) else { return nil }
        previousStart = Int(prior.timeIntervalSince1970)
        previousEnd = Int(min(first, comparisonEnd).timeIntervalSince1970)
        start = Int(first.timeIntervalSince1970)
        end = Int(cutoff.timeIntervalSince1970)
        let component: Calendar.Component = days == 1 ? .hour : .day
        var times = [Int]()
        var cursor = first
        while cursor < cutoff {
            times.append(Int(cursor.timeIntervalSince1970))
            guard let next = calendar.date(byAdding: component, value: 1, to: cursor) else { return nil }
            cursor = next
        }
        times.append(end)
        boundaries = times
        var random = SystemRandomNumberGenerator()
        salt = (0..<4).map { _ in String(format: "%016llx", random.next()) }.joined()
    }
}
