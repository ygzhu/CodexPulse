import Charts
import SwiftUI

private func tokenCount(_ tokens: Int) -> String {
    (Double(tokens) / 1_000).formatted(.number.precision(.fractionLength(0...3))) + "K"
}

private func sampleTime(_ timestamp: Int) -> String {
    Date(timeIntervalSince1970: TimeInterval(timestamp))
        .formatted(.dateTime.month(.twoDigits).day(.twoDigits).hour().minute().locale(Locale(identifier: "zh_CN")))
}

private extension View {
    func usageTile() -> some View {
        background(Color(nsColor: .controlBackgroundColor).opacity(0.85), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.07)))
    }
}

struct UsageView: View {
    let snapshot: UsageSnapshot
    @Binding var days: Int
    let refresh: () -> Void
    let remote: Bool
    @State private var showsModels = false
    @State private var showsQuotaTrends = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            quotaCard
            HStack {
                Text(remote ? "远程用量" : "本机用量").font(.headline)
                Spacer()
                Picker("统计时段", selection: $days) {
                    Text("今日").tag(1)
                    Text("近 7 天").tag(7)
                    Text("近 30 天").tag(30)
                    Text("全部").tag(0)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 245)
            }
            VStack(spacing: 7) {
                HStack(spacing: 8) {
                    metric("累计 Token", tokenCount(snapshot.input + snapshot.output), "square.stack.3d.up", .blue)
                    metric("缓存命中率", cacheRate, "bolt.fill", .green)
                }
                HStack(spacing: 8) {
                    metric("平均速度", averageSpeed, "gauge.with.dots.needle.67percent", .orange)
                    metric("会话数量", snapshot.sessions.formatted(), "bubble.left.and.bubble.right.fill", .indigo)
                }
            }
            if snapshot.buckets.isEmpty {
                Text("这段时间没有可统计的请求。")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 22)
            } else {
                UsageTrend(buckets: snapshot.buckets, days: days)
                    .padding(12)
                    .usageTile()
            }
            if !snapshot.models.isEmpty { models }
            Text(remote
                 ? "按远程机器的时区汇总各账号的主会话，含归档。缓存复用已计入输入量。"
                 : "汇总本机各账号的主会话，含归档。缓存复用已计入输入量。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if snapshot.skipped > 0 {
                Label("有 \(snapshot.skipped) 份日志不可用，统计仅含可读取的记录。", systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .monospacedDigit()
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private var cacheRate: String {
        guard snapshot.cacheInput > 0 else { return "—" }
        return (Double(snapshot.cached) / Double(snapshot.cacheInput))
            .formatted(.percent.precision(.fractionLength(1)))
    }

    private var averageSpeed: String {
        guard let speed = snapshot.speed else { return "—" }
        return speed.formatted(.number.precision(.fractionLength(1))) + " tok/s"
    }

    private func metric(_ label: String, _ value: String, _ icon: String, _ color: Color) -> some View {
        HStack(spacing: 9) {
            Image(systemName: icon)
                .foregroundStyle(color)
                .frame(width: 30, height: 30)
                .background(color.opacity(0.11), in: RoundedRectangle(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(.caption).foregroundStyle(.secondary)
                Text(value)
                    .font(.system(size: 17, weight: .semibold, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .usageTile()
    }

    private var quotaCard: some View {
        let verified = snapshot.source == "current" && snapshot.account?.isEmpty == false
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    showsQuotaTrends.toggle()
                } label: {
                    HStack(spacing: 5) {
                        Text("剩余额度").font(.headline).foregroundStyle(.primary)
                        if !snapshot.quotas.isEmpty { chevron(expanded: showsQuotaTrends) }
                    }
                }
                .buttonStyle(.plain)
                .disabled(snapshot.quotas.isEmpty)
                .help("查看额度变化和消耗速度")
                Spacer(minLength: 0)
                if let latest = snapshot.quotas.first {
                    Text(verified ? "当前会话" : "日志记录 · 账号未确认").foregroundStyle(.secondary)
                    Text(sampleTime(latest.at)).foregroundStyle(.secondary)
                }
                Button(action: refresh) {
                    Image(systemName: "arrow.clockwise").font(.body).frame(width: 18, height: 18)
                }
                .buttonStyle(.borderless)
                .help("重新读取用量")
            }
            .font(.caption)
            if snapshot.quotas.isEmpty {
                Text("暂未找到可用的额度记录。").font(.callout).foregroundStyle(.secondary)
            } else {
                // Staleness and daily budgets age even when the log has no new records.
                TimelineView(.everyMinute) { _ in
                    let now = Date()
                    ForEach(snapshot.quotas, id: \.minutes) { quota in
                        QuotaRow(quota: quota, verified: verified, expanded: showsQuotaTrends, now: now)
                    }
                }
            }
        }
        .padding(12)
        .usageTile()
    }

    private var models: some View {
        let total = snapshot.input + snapshot.output
        let visible = snapshot.models.prefix(showsModels ? snapshot.models.count : 1)
        return VStack(spacing: 8) {
            Button {
                showsModels.toggle()
            } label: {
                HStack {
                    Text("模型使用分布").font(.headline)
                    Spacer()
                    Text("\(snapshot.models.count) 个模型").font(.caption).foregroundStyle(.secondary)
                    chevron(expanded: showsModels)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            ForEach(visible, id: \.name) { model in
                HStack(spacing: 8) {
                    Text(model.name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .help(model.name)
                    if showsModels { Text(tokenCount(model.tokens)).foregroundStyle(.secondary) }
                    if total > 0 {
                        let share = Double(model.tokens) / Double(total)
                        ShareBar(share: share, color: .indigo).frame(width: 90)
                        Text(share.formatted(.percent.precision(.fractionLength(1))))
                            .frame(width: 49, alignment: .trailing)
                    }
                }
                .font(.callout)
            }
        }
        .padding(12)
        .usageTile()
    }

    private func chevron(expanded: Bool) -> some View {
        Image(systemName: expanded ? "chevron.down" : "chevron.right")
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.secondary)
    }
}

private struct ShareBar: View {
    let share: Double
    let color: Color

    var body: some View {
        GeometryReader { frame in
            Capsule().fill(.primary.opacity(0.09))
                .overlay(alignment: .leading) {
                    Capsule().fill(color).frame(width: frame.size.width * share)
                }
        }
        .frame(height: 6)
    }
}

private struct QuotaRow: View {
    let quota: QuotaWindow
    let verified: Bool
    let expanded: Bool
    let now: Date

    var body: some View {
        let stale = quota.isStale(at: now)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(quota.title).fontWeight(.medium)
                if stale && quota.resetsAt != nil { Text("已过期").foregroundStyle(.orange).font(.caption) }
                Spacer()
                if let reset = quota.resetsAt {
                    Text(sampleTime(reset) + " 重置").font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("重置时间未知").font(.caption).foregroundStyle(.secondary)
                }
                Text(quota.remaining / 100, format: .percent.precision(.fractionLength(0...1)))
                    .fontWeight(.semibold)
                    .foregroundStyle(stale ? Color.secondary : Color.primary)
                    .frame(minWidth: 42, alignment: .trailing)
            }
            ShareBar(share: quota.remaining / 100, color: stale || !verified ? .gray : .blue)
            if verified && !stale, let reset = quota.resetsAt {
                let daysLeft = (Double(reset) - now.timeIntervalSince1970) / 86_400
                if daysLeft >= 1 {
                    Text("按剩余时间均分，每日可用 " + String(format: "%.1f%%", quota.remaining / daysLeft))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if expanded {
                if !quota.samples.isEmpty {
                    QuotaTrend(samples: quota.samples)
                }
                Text(forecast(now: now))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func forecast(now: Date) -> String {
        guard verified else { return "账号未确认，仅显示历史记录。" }
        guard !quota.isStale(at: now), let reset = quota.resetsAt else { return "等待新的额度记录。" }
        guard quota.remaining > 0 else { return "本周期额度已用尽。" }

        // Avoid extrapolating short bursts or a change in the available allowance.
        let minimumSpanMs = 10 * 60 * 1_000
        guard quota.samples.count >= 3, let first = quota.samples.first, let last = quota.samples.last,
              last.atMs - first.atMs >= minimumSpanMs,
              zip(quota.samples, quota.samples.dropFirst()).allSatisfy({ earlier, later in
                  earlier.remaining >= later.remaining
              }) else { return "缺少连续样本，暂不预测耗尽时间。" }
        let elapsedHours = Double(last.atMs - first.atMs) / 3_600_000
        let perHour = (first.remaining - last.remaining) / elapsedHours
        guard perHour > 0 else { return "采样期间额度未下降。" }
        let exhaustion = Double(last.at) + last.remaining * 3_600 / perHour
        let rate = perHour < 0.1 ? "不足 0.1" : String(format: "约 %.1f", perHour)
        let pace = "每小时消耗\(rate) 个百分点"
        if exhaustion >= Double(reset) { return pace + "，预计可用至重置。" }
        if exhaustion <= now.timeIntervalSince1970 { return pace + "，等待新记录。" }
        return pace + "，预计 " + sampleTime(Int(exhaustion)) + " 耗尽。"
    }
}

private enum TokenSeries: String, CaseIterable {
    case input = "输入"
    case output = "输出"
    case cached = "缓存复用"

    var color: Color {
        switch self {
        case .input: .blue
        case .output: .orange
        case .cached: .green
        }
    }

    func count(in bucket: UsageBucket) -> Int? {
        switch self {
        case .input: bucket.input
        case .output: bucket.output
        case .cached: bucket.cached
        }
    }
}

private struct UsageTrend: View {
    let buckets: [UsageBucket]
    let days: Int
    @State private var hovered: Int?

    private func label(_ bucket: UsageBucket) -> String {
        let date = Date(timeIntervalSince1970: Double(bucket.at))
        var style = Date.FormatStyle().locale(Locale(identifier: "zh_CN"))
        if let offset = bucket.utcOffsetSeconds, let zone = TimeZone(secondsFromGMT: offset) {
            style.timeZone = zone
        }
        switch days {
        case 1: return date.formatted(style.hour().minute())
        case 0: return date.formatted(style.year().month())
        default: return date.formatted(style.month().day())
        }
    }

    var body: some View {
        let selection = buckets.first { $0.at == hovered }
        VStack(spacing: 7) {
            HStack {
                Text("Token 消耗趋势").font(.headline)
                Spacer()
                if let selection {
                    Text(label(selection))
                } else if let first = buckets.first, let last = buckets.last {
                    Text(first.at == last.at ? label(first) : label(first) + " – " + label(last))
                }
            }
            .font(.caption)
            Chart {
                ForEach(TokenSeries.allCases, id: \.self) { series in
                    ForEach(buckets, id: \.at) { bucket in
                        if let tokens = series.count(in: bucket) {
                            LineMark(x: .value("时间", bucket.at), y: .value("Token", tokens),
                                     series: .value("类别", series.rawValue))
                                .foregroundStyle(series.color)
                                .lineStyle(StrokeStyle(lineWidth: 1.8, lineJoin: .round))
                            PointMark(x: .value("时间", bucket.at), y: .value("Token", tokens))
                                .foregroundStyle(series.color)
                                .symbolSize(bucket.at == hovered ? 38 : 10)
                        }
                    }
                }
                if let selection {
                    RuleMark(x: .value("时间", selection.at)).foregroundStyle(.secondary.opacity(0.45))
                }
            }
            .chartXScale(domain: .automatic(includesZero: false))
            .chartXAxis(.hidden)
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                    AxisGridLine()
                    if let tokens = value.as(Int.self) {
                        AxisValueLabel(tokenCount(tokens))
                    }
                }
            }
            .frame(height: 76)
            .chartOverlay { proxy in
                TrendHover(proxy: proxy, timestamps: buckets.map(\.at), hovered: $hovered)
            }
            HStack {
                ForEach(TokenSeries.allCases, id: \.self) { series in
                    HStack(spacing: 4) {
                        Circle().fill(series.color).frame(width: 6, height: 6)
                        Text(series.rawValue).foregroundStyle(.secondary)
                        if let selection {
                            Text(series.count(in: selection).map(tokenCount) ?? "—")
                                .fontWeight(.medium)
                        }
                    }
                    if series != .cached { Spacer(minLength: 0) }
                }
            }
            .font(.caption)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
        }
    }
}

private struct QuotaTrend: View {
    let samples: [QuotaPoint]
    @State private var hovered: Int?

    var body: some View {
        VStack(spacing: 3) {
            Chart {
                ForEach(samples, id: \.atMs) { point in
                    LineMark(x: .value("时间", point.atMs), y: .value("剩余", point.remaining))
                    PointMark(x: .value("时间", point.atMs), y: .value("剩余", point.remaining))
                        .symbolSize(point.atMs == hovered ? 35 : 8)
                }
            }
            .chartXScale(domain: .automatic(includesZero: false))
            .chartXAxis(.hidden)
            .chartYAxis(.hidden)
            .chartYScale(domain: 0...100)
            .foregroundStyle(.blue)
            .frame(height: 48)
            .chartOverlay { proxy in
                TrendHover(proxy: proxy, timestamps: samples.map(\.atMs), hovered: $hovered)
            }
            if let selected = samples.first(where: { $0.atMs == hovered }) {
                Text(sampleTime(selected.at) + String(format: " · 剩余 %.1f%%", selected.remaining))
            } else if let first = samples.first, let last = samples.last {
                Text(first.at == last.at ? sampleTime(first.at) : sampleTime(first.at) + " – " + sampleTime(last.at))
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.vertical, 4)
    }
}

private struct TrendHover: View {
    let proxy: ChartProxy
    let timestamps: [Int]
    @Binding var hovered: Int?

    var body: some View {
        GeometryReader { geometry in
            Rectangle()
                .fill(.clear)
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    guard case let .active(location) = phase, let frame = proxy.plotFrame else {
                        hovered = nil
                        return
                    }
                    let x = location.x - geometry[frame].minX
                    guard let time = proxy.value(atX: x, as: Int.self) else { return }
                    hovered = timestamps.min { abs($0 - time) < abs($1 - time) }
                }
        }
    }
}
