import Foundation

@main
struct AnalysisTests {
    static func main() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        func date(_ month: Int, _ day: Int, hour: Int = 0) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour))!
        }
        let now = date(12, 18, hour: 12)
        func interval(_ start: Date, _ end: Date, period: AnalysisPeriod = .custom,
                      activity: Bool = false) -> AnalysisInterval? {
            AnalysisInterval(period: period, activity: activity, from: start, through: end,
                             now: now, calendar: calendar)
        }
        let spring = date(3, 8)
        let fall = date(11, 1)
        for (day, hours) in [(spring, 23), (fall, 25)] {
            let range = interval(day, day)!
            precondition(range.boundaries.count == hours + 1)
            precondition(range.start == Int(day.timeIntervalSince1970))
            precondition(range.end - range.start == hours * 3600)
            precondition(range.previousEnd == range.start)
            precondition(zip(range.boundaries, range.boundaries.dropFirst()).allSatisfy(<))
        }
        let today = interval(now, now, period: .today)!
        precondition(today.previousEnd == Int(date(12, 17, hour: 12).timeIntervalSince1970) + 1)
        precondition(today.end == Int(now.timeIntervalSince1970) + 1)
        precondition(today.salt.count == 64 && today.salt.allSatisfy(\.isHexDigit))
        let week = interval(now, now, period: .week)!
        precondition(week.boundaries.count == 8 && week.salt != today.salt)
        precondition(week.previousEnd == Int(date(12, 11, hour: 12).timeIntervalSince1970) + 1)
        precondition(interval(now, now, activity: true)!.boundaries.count == 365)
        precondition(interval(fall, spring) == nil)
        precondition(interval(now, date(12, 19)) == nil)
        let tooLongAgo = calendar.date(byAdding: .day, value: -366, to: now)!
        precondition(interval(tooLongAgo, now) == nil)
        print("Analytics date ranges and per-query keys passed")
    }
}
