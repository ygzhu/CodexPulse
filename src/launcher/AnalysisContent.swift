import SwiftUI

extension View {
    func analysisTile() -> some View {
        let outline = RoundedRectangle(cornerRadius: 14)
        return padding(16)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background(Color(nsColor: .controlBackgroundColor), in: outline)
            .overlay(outline.strokeBorder(.primary.opacity(0.08)))
    }
}

extension AppLanguage {
    func modelName(_ name: String) -> String {
        localizedCoreMessage(name, language: rawValue)
    }

    func projectSource(_ project: AnalysisProject, names: [String: String]) -> String {
        names[project.source] ?? text("来源未知", "Unknown source")
    }

    func projectName(_ project: AnalysisProject) -> String {
        project.name ?? text("未归类", "Unclassified")
    }
}

extension AnalysisTotals {
    var tokenCountLabel: String {
        requests > 0 ? tokenCount(tokens) : "—"
    }

    var speedLabel: String {
        guard let speed else { return "—" }
        return speed.formatted(.number.precision(.fractionLength(1))) + " tok/s"
    }

    var cacheLabel: String {
        guard let hitRate else { return "—" }
        return hitRate.formatted(.number.precision(.fractionLength(1))) + "%"
    }

    func fraction(of total: Int) -> Double {
        guard total > 0 else { return 0 }
        return Double(tokens) / Double(total)
    }
}

struct AnalysisContent: View {
    let page: AnalysisPage
    let report: AnalysisReport
    let boundaries: [Int]
    let language: AppLanguage
    let sourceNames: [String: String]
    let selectPage: (AnalysisPage) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch page {
            case .overview:
                overview
            case .projects:
                ProjectAnalysis(projects: report.projects, boundaries: boundaries,
                                language: language, sourceNames: sourceNames)
            case .models:
                AnalysisModelTable(models: report.models, language: language)
            case .activity:
                let period = AnalysisTimeline(buckets: report.buckets, boundaries: boundaries)
                AnalysisActivity(days: period.points, language: language)
            }
        }
        .font(.system(size: 13))
        .monospacedDigit()
    }

    private var overview: some View {
        let period = AnalysisTimeline(buckets: report.buckets, boundaries: boundaries)
        return VStack(spacing: 14) {
            HStack(spacing: 12) {
                ForEach(Metric.allCases, id: \.self) { metric in
                    summary(metric, period: period)
                }
            }
            AnalysisTrend(period: period, language: language)
            HStack(alignment: .top, spacing: 14) {
                VStack(spacing: 12) {
                    sectionLink(language.text("项目用量", "Usage by project"), destination: .projects)
                    projectSummary
                }
                .frame(minHeight: 145, alignment: .topLeading)
                .analysisTile()
                VStack(spacing: 12) {
                    sectionLink(language.text("模型分布", "Model mix"), destination: .models)
                    let recorded = report.models.filter { $0.totals.requests > 0 }
                    AnalysisModelMix(models: recorded, language: language)
                }
                .frame(minHeight: 145, alignment: .topLeading)
                .analysisTile()
            }
        }
    }

    private func sectionLink(_ title: String, destination: AnalysisPage) -> some View {
        Button {
            selectPage(destination)
        } label: {
            HStack {
                Text(title).font(.system(size: 14, weight: .semibold))
                Spacer()
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var projectSummary: some View {
        let recorded = report.projects.lazy.filter { $0.totals.requests > 0 }
        if recorded.isEmpty {
            Text(language.text("没有项目记录", "No projects recorded")).foregroundStyle(.secondary)
        } else {
            ForEach(Array(recorded.prefix(4))) { project in
                let label = language.projectName(project)
                let origin = language.projectSource(project, names: sourceNames)
                let share = project.totals.fraction(of: report.current.tokens)
                HStack(spacing: 10) {
                    Text(label)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    GeometryReader { bounds in
                        Capsule().fill(.secondary.opacity(0.12))
                            .overlay(alignment: .leading) {
                                Capsule().fill(.blue).frame(width: bounds.size.width * share)
                            }
                    }
                    .frame(maxWidth: .infinity, maxHeight: 7)
                    Text(project.totals.tokenCountLabel)
                        .fontWeight(.medium)
                        .frame(width: 85, alignment: .trailing)
                        .minimumScaleFactor(0.75)
                        .lineLimit(1)
                }
                .help("\(label) · \(origin)")
                .font(.system(size: 12))
            }
        }
    }

    private enum Metric: CaseIterable {
        case tokens, hits, speed

        var icon: String {
            switch self {
            case .tokens: "chart.bar.fill"
            case .hits: "chart.pie"
            case .speed: "gauge.with.dots.needle.67percent"
            }
        }

        var color: Color {
            switch self {
            case .tokens: .blue
            case .hits: .mint
            case .speed: .purple
            }
        }

        func title(in language: AppLanguage) -> String {
            switch self {
            case .tokens: language.text("累计 Token", "Total tokens")
            case .hits: language.text("缓存命中率", "Cache hit rate")
            case .speed: language.text("平均速度", "Avg. speed")
            }
        }

        func value(in totals: AnalysisTotals) -> Double? {
            switch self {
            case .tokens: totals.requests > 0 ? Double(totals.tokens) : nil
            case .hits: totals.hitRate
            case .speed: totals.speed
            }
        }

        func label(in totals: AnalysisTotals) -> String {
            switch self {
            case .tokens: totals.tokenCountLabel
            case .hits: totals.cacheLabel
            case .speed: totals.speedLabel
            }
        }
    }

    private func comparison(for metric: Metric) -> String {
        guard let current = metric.value(in: report.current),
              let previous = metric.value(in: report.previous) else {
            return language.text("无可比数据", "No comparison")
        }
        func signedChange(_ value: Double) -> String {
            let rounded = (value * 10).rounded() / 10
            return rounded == 0 ? "0.0" : String(format: "%+.1f", rounded)
        }
        let change = current - previous
        if metric == .hits {
            let points = signedChange(change)
            return language.text("环比 \(points) 个百分点", "\(points) pp vs prior")
        }
        guard previous > 0 else { return language.text("上期为零", "Prior value was zero") }
        let percent = signedChange(change / previous * 100) + "%"
        return language.text("环比 \(percent)", "\(percent) vs prior")
    }

    private func summary(_ metric: Metric, period: AnalysisTimeline) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: metric.icon).foregroundStyle(metric.color)
                Text(metric.title(in: language)).foregroundStyle(.secondary)
            }
            .font(.system(size: 12, weight: .medium))
            Text(metric.label(in: report.current))
                .font(.system(size: 24, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            HStack(spacing: 6) {
                Text(comparison(for: metric))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .layoutPriority(1)
                Spacer(minLength: 0)
                AnalysisSparkline(values: period.points.map { point in
                    point.totals.flatMap(metric.value)
                }, color: metric.color)
                .frame(maxWidth: 74, maxHeight: 22)
            }
            .frame(height: 20)
        }
        .analysisTile()
        .help(language.text("上一时段", "Previous period") + " · " + metric.label(in: report.previous))
    }
}
