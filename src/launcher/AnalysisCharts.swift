import SwiftUI

struct AnalysisTimeline {
    struct Point {
        let at: Int
        let totals: AnalysisTotals?
        let model: String?
        var date: Date { Date(timeIntervalSince1970: TimeInterval(at)) }

        var clock: String {
            let calendar = Calendar.current
            let hour = calendar.component(.hour, from: date)
            let minute = calendar.component(.minute, from: date)
            return String(format: "%02d:%02d", hour, minute)
        }
    }

    let points: [Point]

    init(buckets: [AnalysisBucket], boundaries: [Int]) {
        let records = Dictionary(uniqueKeysWithValues: buckets.map { ($0.at, $0) })
        points = boundaries.dropLast().map { start in
            let record = records[start]
            return Point(at: start, totals: record?.totals, model: record?.model)
        }
    }
}

// Leave a gap wherever no measurement was recorded, including in the small charts.
struct AnalysisSparkline: View {
    let values: [Double?]
    let color: Color

    var body: some View {
        Canvas { context, size in
            let known = values.compactMap { $0 }
            guard known.count > 1, let low = known.min(), let high = known.max() else { return }
            var trace = Path()
            var connected = false
            for (index, value) in values.enumerated() {
                guard let value else {
                    connected = false
                    continue
                }
                let fraction = high == low ? 0.5 : (value - low) / (high - low)
                let point = CGPoint(x: size.width * Double(index) / Double(values.count - 1),
                                    y: size.height * (1 - fraction))
                if connected { trace.addLine(to: point) }
                else { trace.move(to: point) }
                connected = true
            }
            context.stroke(trace, with: .color(color), style: StrokeStyle(lineWidth: 1.8, lineJoin: .round))
        }
        .accessibilityHidden(true)
    }
}

struct AnalysisTrend: View {
    let period: AnalysisTimeline
    let language: AppLanguage
    @State private var hovered: Int?

    private var series: [TrendLine<AnalysisTimeline.Point>] {
        [
            TrendLine(name: language.text("输入", "Input"), color: .blue) { point in
                guard let totals = point.totals, totals.requests > 0 else { return nil }
                return Double(totals.input)
            },
            TrendLine(name: language.text("缓存复用", "Cached"), color: .mint) { point in
                guard let totals = point.totals, totals.cacheInput > 0 else { return nil }
                return Double(totals.cached)
            },
            TrendLine(name: language.text("输出", "Output"), color: .orange) { point in
                guard let totals = point.totals, totals.requests > 0 else { return nil }
                return Double(totals.output)
            }
        ]
    }

    private var hourly: Bool {
        let points = period.points
        return points.count < 2 || Calendar.current.isDate(points[0].date, inSameDayAs: points[1].date)
    }

    private func label(_ point: AnalysisTimeline.Point) -> String {
        if hourly {
            return point.clock
        }
        return point.date.formatted(.dateTime.month(.twoDigits).day(.twoDigits).locale(language.locale))
    }

    var body: some View {
        let peak = period.points.compactMap { point in
            point.totals.map { max($0.input, $0.output) }
        }.max()
        let axis = TrendAxis.tokens(peak: peak ?? 0)
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(language.text("Token 消耗趋势", "Token usage")).font(.system(size: 14, weight: .semibold))
                Spacer()
                legend(axis: axis)
            }
            if period.points.contains(where: { ($0.totals?.requests ?? 0) > 0 }) {
                chart(axis: axis)
            } else {
                Text(language.text("这段时间没有可统计的请求。", "No requests recorded for this period."))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 170)
            }
        }
        .analysisTile()
    }

    @ViewBuilder private func legend(axis: TrendAxis) -> some View {
        let point = period.points.first { $0.at == hovered }
        HStack(spacing: 14) {
            if let point {
                if hourly {
                    let zone = TimeZone.current.abbreviation(for: point.date) ?? ""
                    Text("\(point.clock) \(zone)")
                } else {
                    Text(point.date.formatted(.dateTime.year().month().day().locale(language.locale)))
                }
            }
            ForEach(series, id: \.name) { line in
                HStack(spacing: 5) {
                    Circle().fill(line.color).frame(width: 7, height: 7)
                    Text(line.name)
                    if let point {
                        Text(line.value(point).map(axis.label) ?? "—").foregroundStyle(.primary)
                    }
                }
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }

    private func chart(axis: TrendAxis) -> some View {
        let points = period.points
        let count = min(points.count, 7)
        return VStack(spacing: 9) {
            TrendPlot(samples: points, time: \.at, timeLabel: label, lines: series,
                      axis: axis, hovered: $hovered, language: language)
                .frame(height: 150)
                .padding(.vertical, 6)
                .padding(.trailing, 12)
            GeometryReader { geometry in
                let timeline = TrendTimeline(timestamps: points.map(\.at), width: geometry.size.width)
                ForEach(0..<count, id: \.self) { index in
                    let point = points[index * (points.count - 1) / max(1, count - 1)]
                    Text(label(point))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize()
                        .position(x: timeline.position(at: point.at), y: 7)
                }
            }
            .frame(height: 14)
            .padding(.leading, 42)
            .padding(.trailing, 15)
        }
    }
}

struct AnalysisActivity: View {
    let days: [AnalysisTimeline.Point]
    let language: AppLanguage
    @State private var selectedDay: Int?

    var body: some View {
        if let first = days.first, let last = days.last {
            let latest = days.last { ($0.totals?.requests ?? 0) > 0 }
            let selected = days.first { $0.at == selectedDay } ?? latest ?? last
            let maximum = days.compactMap { $0.totals?.tokens }.max() ?? 0
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text(language.text("每日 Token 用量", "Daily token usage"))
                        .font(.system(size: 14, weight: .semibold))
                    Spacer()
                    scale
                }
                HStack(alignment: .top, spacing: 8) {
                    weekdays(start: first.date)
                    cells(days: days, maximum: maximum)
                }
                HStack {
                    Text(dateLabel(first.date))
                    Spacer()
                    Text(dateLabel(last.date))
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                Divider()
                detail(selected)
            }
            .analysisTile()
        }
    }

    private let rows = 7

    private func dateLabel(_ date: Date) -> String {
        date.formatted(.dateTime.year().month().day().locale(language.locale))
    }

    private func weekdays(start: Date) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(0..<rows, id: \.self) { index in
                if let day = Calendar.current.date(byAdding: .day, value: index, to: start) {
                    Text(day.formatted(.dateTime.weekday(.abbreviated).locale(language.locale)))
                        .frame(maxHeight: .infinity)
                }
            }
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .frame(width: 32, height: 112)
    }

    private func cells(days: [AnalysisTimeline.Point], maximum: Int) -> some View {
        let columns = (days.count + rows - 1) / rows
        return GeometryReader { bounds in
            let width = bounds.size.width / CGFloat(columns)
            let height = bounds.size.height / CGFloat(rows)
            Canvas { context, _ in
                for (index, day) in days.enumerated() {
                    let column = index / rows
                    let row = index % rows
                    let cell = CGRect(x: CGFloat(column) * width, y: CGFloat(row) * height,
                                      width: width, height: height).insetBy(dx: 1, dy: 1)
                    let shape = Path(roundedRect: cell, cornerRadius: 2)
                    let tint = intensity(day.totals, maximum: maximum)
                    context.fill(shape, with: .color(tint))
                    if day.at == selectedDay {
                        context.stroke(shape, with: .color(.primary), lineWidth: 1.5)
                    }
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                guard case let .active(location) = phase, width > 0, height > 0 else { return }
                let row = Int(location.y / height)
                let index = Int(location.x / width) * rows + row
                if row < rows && days.indices.contains(index) {
                    selectedDay = days[index].at
                }
            }
            .accessibilityElement()
            .accessibilityLabel(language.text("每日用量", "Daily usage"))
            .accessibilityAdjustableAction { direction in
                let prior = days.firstIndex { $0.at == selectedDay } ?? days.count - 1
                let next = direction == .increment ? prior + 1 : prior - 1
                if days.indices.contains(next) { selectedDay = days[next].at }
            }
        }
        .frame(height: 112)
    }

    private func intensity(_ totals: AnalysisTotals?, maximum: Int) -> Color {
        guard let totals, totals.requests > 0 else { return .secondary.opacity(0.12) }
        return .blue.opacity(0.20 + 0.80 * totals.fraction(of: maximum))
    }

    private var scale: some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2).fill(.secondary.opacity(0.12)).frame(width: 12, height: 12)
            Text(language.text("未记录", "No record")).padding(.trailing, 10)
            Text(language.text("少", "Less"))
            ForEach(1...5, id: \.self) { step in
                RoundedRectangle(cornerRadius: 2).fill(.blue.opacity(Double(step) / 5))
                    .frame(width: 12, height: 12)
            }
            Text(language.text("多", "More"))
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    @ViewBuilder private func detail(_ day: AnalysisTimeline.Point) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(dateLabel(day.date)).font(.headline)
            if let totals = day.totals, totals.requests > 0 {
                HStack(spacing: 22) {
                    amount(language.text("累计 Token", "Total tokens"), tokenCount(totals.tokens))
                    amount(language.text("会话", "Sessions"), totals.sessions.formatted())
                    amount(language.text("请求", "Requests"), totals.requests.formatted())
                    amount(language.text("缓存命中率", "Cache hit rate"), totals.cacheLabel)
                    amount(language.text("主要模型", "Top model"), day.model.map(language.modelName) ?? "—")
                }
            } else {
                Text(language.text("当天没有可用的请求记录。", "No request records for this day."))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(minHeight: 80, alignment: .topLeading)
    }

    private func amount(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.headline).lineLimit(1).help(value)
        }
    }
}
