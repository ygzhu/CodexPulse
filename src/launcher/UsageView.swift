import SwiftUI

private extension View {
    func usageTile() -> some View {
        background(Color(nsColor: .controlBackgroundColor).opacity(0.85), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.07)))
    }
}

struct UsagePeriodPicker: View {
    @Environment(\.pulseLanguage) private var language
    @Binding var days: Int

    var body: some View {
        Picker(language.text("统计时段", "Reporting period"), selection: $days) {
            Text(language.text("今日", "Today")).tag(1)
            Text(language.text("近 7 天", "7 days")).tag(7)
            Text(language.text("近 30 天", "30 days")).tag(30)
            Text(language.text("全部", "All")).tag(0)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(width: 245)
    }
}

struct UsageView: View {
    let snapshot: UsageSnapshot
    @Environment(\.pulseLanguage) private var language
    @Binding var days: Int
    let refresh: () -> Void
    let remote: Bool
    @State private var showsModels = false
    @State private var showsQuotaTrends = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if snapshot.source != "offline" { quotaCard }
            HStack {
                Text(periodTitle).font(.headline)
                Spacer()
                UsagePeriodPicker(days: $days)
            }
            VStack(spacing: 7) {
                HStack(spacing: 8) {
                    metric(language.text(
                        "累计 Token",
                        "Total tokens"
                    ), tokenCount(snapshot.input + snapshot.output), "square.stack.3d.up", .blue)
                    metric(language.text("缓存命中率", "Cache hit rate"), cacheRate, "bolt.fill", .green)
                }
                HStack(spacing: 8) {
                    metric(language.text("平均速度", "Average speed"), averageSpeed, "gauge.with.dots.needle.67percent", .orange)
                    if let requests = snapshot.requests {
                        let counts = "\(snapshot.sessions.formatted()) / \(requests.formatted())"
                        metric(language.text("会话 / 模型请求", "Sessions / requests"), counts,
                               "bubble.left.and.bubble.right.fill", .indigo)
                    } else {
                        metric(language.text("会话数量", "Sessions"), snapshot.sessions.formatted(),
                               "bubble.left.and.bubble.right.fill", .indigo)
                    }
                }
            }
            if snapshot.buckets.isEmpty {
                Text(language.text("这段时间没有可统计的请求。", "No requests recorded for this period."))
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
                 ? language.text(
                     "按远程机器的时区汇总各账号的主会话，含归档。缓存复用已计入输入量。",
                     "Main conversations across accounts, including archives, in the remote time zone. Input includes cached tokens."
                 )
                 : language.text(
                     "汇总本机各账号的主会话，含归档。缓存复用已计入输入量。",
                     "Main chats for all accounts, including archives. Input includes cache."
                 ))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if snapshot.skipped > 0 {
                Label(language.text(
                    "有 \(snapshot.skipped) 份日志不可用，统计仅含可读取的记录。",
                    "Unavailable logs · \(snapshot.skipped). Only readable logs are counted."
                ), systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .monospacedDigit()
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private var periodTitle: String {
        if snapshot.source == "offline" { return language.text("离线统计", "Offline usage") }
        return remote ? language.text("远程用量", "Remote usage") : language.text("本机用量", "Mac usage")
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
                        Text(language.text("剩余额度", "Quota left")).font(.headline).foregroundStyle(.primary)
                        if !snapshot.quotas.isEmpty { chevron(expanded: showsQuotaTrends) }
                    }
                }
                .buttonStyle(.plain)
                .disabled(snapshot.quotas.isEmpty)
                .help(language.text("查看额度变化和消耗速度", "Show quota trend and usage rate"))
                Spacer(minLength: 0)
                if let latest = snapshot.quotas.first {
                    let source = verified
                        ? language.text("当前会话", "Current chat")
                        : language.text("日志记录 · 账号未确认", "Log · Unverified")
                    Text(source).foregroundStyle(.secondary)
                    Text(language.sampleTime(latest.at)).foregroundStyle(.secondary)
                }
                Button(action: refresh) {
                    Image(systemName: "arrow.clockwise").font(.body).frame(width: 18, height: 18)
                }
                .buttonStyle(.borderless)
                .help(language.text("重新读取用量", "Refresh usage"))
            }
            .font(.caption)
            if snapshot.quotas.isEmpty {
                Text(language.text("暂未找到可用的额度记录。", "No quota data available yet.")).font(.callout).foregroundStyle(.secondary)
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
                    Text(language.text("模型使用分布", "Model usage")).font(.headline)
                    Spacer()
                    let count = snapshot.models.count
                    let englishCount = count == 1 ? "1 model" : "\(count) models"
                    Text(language.text("\(count) 个模型", englishCount))
                        .font(.caption).foregroundStyle(.secondary)
                    chevron(expanded: showsModels)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            ForEach(visible, id: \.name) { model in
                HStack(spacing: 8) {
                    let name = localizedCoreMessage(model.name, language: language.rawValue)
                    Text(name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .help(name)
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
    @Environment(\.pulseLanguage) private var language
    let quota: QuotaWindow
    let verified: Bool
    let expanded: Bool
    let now: Date

    var body: some View {
        let stale = quota.isStale(at: now)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(quota.title(in: language)).fontWeight(.medium)
                if stale && quota.resetsAt != nil { Text(language.text("已过期", "Expired")).foregroundStyle(.orange).font(.caption) }
                Spacer()
                if let reset = quota.resetsAt {
                    let timestamp = language.sampleTime(reset)
                    Text(language.text("\(timestamp) 重置", "Resets \(timestamp)")).font(.caption).foregroundStyle(.secondary)
                } else {
                    Text(language.text("重置时间未知", "Reset time unknown")).font(.caption).foregroundStyle(.secondary)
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
                    Text(language.text(
                        "按剩余时间均分，每日可用 ",
                        "Daily budget until reset · "
                    ) + String(format: "%.1f%%", quota.remaining / daysLeft))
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
        guard verified else { return language.text("账号未确认，仅显示历史记录。", "Unverified account. Showing history only.") }
        guard !quota.isStale(at: now), let reset = quota.resetsAt else {
            return language.text("等待新的额度记录。", "Waiting for a new quota sample.")
        }
        guard quota.remaining > 0 else { return language.text("本周期额度已用尽。", "Quota exhausted for this period.") }

        // Avoid extrapolating short bursts or a change in the available allowance.
        let minimumSpanMs = 10 * 60 * 1_000
        guard quota.samples.count >= 3, let first = quota.samples.first, let last = quota.samples.last,
              last.atMs - first.atMs >= minimumSpanMs,
              zip(quota.samples, quota.samples.dropFirst()).allSatisfy({ earlier, later in
                  earlier.remaining >= later.remaining
              }) else {
            return language.text("缺少连续样本，暂不预测耗尽时间。", "Not enough consecutive samples to estimate depletion.")
        }
        let elapsedHours = Double(last.atMs - first.atMs) / 3_600_000
        let perHour = (first.remaining - last.remaining) / elapsedHours
        guard perHour > 0 else { return language.text("采样期间额度未下降。", "Quota did not decrease during sampling.") }
        let exhaustion = Double(last.at) + last.remaining * 3_600 / perHour
        let rate = perHour < 0.1
            ? language.text("不足 0.1", "Under 0.1")
            : String(format: language.text("约 %.1f", "About %.1f"), perHour)
        let pace = language.text("每小时消耗\(rate) 个百分点", "\(rate) percentage points per hour")
        if exhaustion >= Double(reset) {
            return pace + language.text("，预计可用至重置。", ". Expected to last until reset.")
        }
        if exhaustion <= now.timeIntervalSince1970 {
            return pace + language.text("，等待新记录。", ". Waiting for a new sample.")
        }
        let estimate = language.sampleTime(Int(exhaustion))
        return pace + language.text("，预计 \(estimate) 耗尽。", ". Estimated depletion at \(estimate).")
    }
}

private enum TokenSeries: CaseIterable {
    case input, output, cached

    func name(in language: AppLanguage) -> String {
        switch self {
        case .input: language.text("输入", "Input")
        case .output: language.text("输出", "Output")
        case .cached: language.text("缓存复用", "Cached")
        }
    }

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
    @Environment(\.pulseLanguage) private var language
    @State private var hovered: Int?

    private func label(_ bucket: UsageBucket) -> String {
        let date = Date(timeIntervalSince1970: Double(bucket.at))
        var style = Date.FormatStyle().locale(language.locale)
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
                Text(language.text("Token 消耗趋势", "Token usage")).font(.headline)
                Spacer()
                if let selection {
                    Text(label(selection))
                } else if let first = buckets.first, let last = buckets.last {
                    Text(first.at == last.at ? label(first) : label(first) + " – " + label(last))
                }
            }
            .font(.caption)
            let peak = buckets.reduce(0) { largest, bucket in
                max(largest, bucket.input, bucket.output, bucket.cached ?? 0)
            }
            let lines = TokenSeries.allCases.map { series in
                TrendLine<UsageBucket>(name: series.name(in: language), color: series.color) { bucket in
                    series.count(in: bucket).map(Double.init)
                }
            }
            TrendPlot(samples: buckets, time: \.at, timeLabel: label, lines: lines,
                      axis: .tokens(peak: peak), hovered: $hovered, language: language)
                .frame(height: 76)
            HStack {
                ForEach(TokenSeries.allCases, id: \.self) { series in
                    HStack(spacing: 4) {
                        Circle().fill(series.color).frame(width: 6, height: 6)
                        Text(series.name(in: language)).foregroundStyle(.secondary)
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
    @Environment(\.pulseLanguage) private var language
    @State private var hovered: Int?

    var body: some View {
        VStack(spacing: 3) {
            let axis = TrendAxis.quota(in: language)
            let remaining = TrendLine<QuotaPoint>(name: axis.title, color: .blue) { $0.remaining }
            TrendPlot(samples: samples, time: \.atMs, timeLabel: { language.sampleTime($0.at) },
                      lines: [remaining], axis: axis, hovered: $hovered, language: language)
                .frame(height: 48)
            if let selected = samples.first(where: { $0.atMs == hovered }) {
                let format = language.text(" · 剩余 %.1f%%", " · %.1f%% left")
                Text(language.sampleTime(selected.at) + String(format: format, selected.remaining))
            } else if let first = samples.first, let last = samples.last {
                let start = language.sampleTime(first.at)
                Text(first.at == last.at ? start : start + " – " + language.sampleTime(last.at))
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.vertical, 4)
    }
}
