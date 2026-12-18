import SwiftUI

struct AnalysisModelMix: View {
    let models: [AnalysisModel]
    let language: AppLanguage

    private struct Segment {
        let label: String
        let tokens: Int
        let color: Color
    }

    private var segments: [Segment] {
        let colors: [Color] = [.blue, .mint, .purple]
        var result = zip(models, colors).map { model, color in
            Segment(label: language.modelName(model.name), tokens: model.totals.tokens, color: color)
        }
        let remaining = models.dropFirst(colors.count)
        if !remaining.isEmpty {
            let tokens = remaining.reduce(0) { $0 + $1.totals.tokens }
            result.append(Segment(label: language.text("其他", "Other"), tokens: tokens, color: .orange))
        }
        return result
    }

    var body: some View {
        let groups = segments
        let total = groups.reduce(0) { $0 + $1.tokens }
        if total > 0 {
            HStack(spacing: 16) {
                ring(groups, total: total)
                VStack(spacing: 10) {
                    ForEach(groups.indices, id: \.self) { index in
                        let group = groups[index]
                        HStack(spacing: 6) {
                            Circle().fill(group.color).frame(width: 7, height: 7)
                            Text(group.label)
                                .truncationMode(.middle)
                                .lineLimit(1)
                                .help(group.label)
                            Spacer(minLength: 4)
                            Text((Double(group.tokens) / Double(total)).formatted(.percent.precision(.fractionLength(0...1))))
                                .fontWeight(.medium)
                                .fixedSize()
                        }
                        .font(.system(size: 12))
                    }
                }
            }
        } else {
            Text(language.text("没有模型用量记录", "No model usage recorded")).foregroundStyle(.secondary)
        }
    }

    private func ring(_ groups: [Segment], total: Int) -> some View {
        ZStack {
            Canvas { context, size in
                let lineWidth = size.width * 0.13
                let bounds = CGRect(origin: .zero, size: size).insetBy(dx: lineWidth / 2, dy: lineWidth / 2)
                let circle = Path(ellipseIn: bounds)
                var position = 0.0
                for group in groups {
                    let share = Double(group.tokens) / Double(total)
                    let gap = groups.count > 1 ? min(0.005, share / 5) : 0
                    let arc = circle.trimmedPath(from: position, to: position + share - gap)
                    context.stroke(arc, with: .color(group.color), lineWidth: lineWidth)
                    position += share
                }
            }
            .rotationEffect(.degrees(-90))
            VStack(spacing: 0) {
                Text(models.count.formatted()).font(.system(size: 21, weight: .semibold))
                Text(language.text("个模型", models.count == 1 ? "model" : "models"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 104, height: 104)
    }
}

struct ProjectAnalysis: View {
    let projects: [AnalysisProject]
    let boundaries: [Int]
    let language: AppLanguage
    let sourceNames: [String: String]
    @State private var selectedID: String?

    var body: some View {
        if let project = projects.first(where: { $0.id == selectedID }) {
            detail(project)
        } else {
            VStack(alignment: .leading, spacing: 12) {
                Text(language.text("按来源区分同名项目。选择项目查看趋势和模型。", "Projects with the same name are listed by machine. Select one to see trends and models."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if !projects.isEmpty {
                    rowHeader
                    ForEach(projects) { project in
                        Divider()
                        Button {
                            selectedID = project.id
                        } label: {
                            row(project)
                        }
                        .buttonStyle(.plain)
                    }
                } else {
                    Text(language.text("没有可用的项目记录。", "No projects recorded."))
                }
            }
            .analysisTile()
        }
    }

    private func source(_ project: AnalysisProject) -> String {
        language.projectSource(project, names: sourceNames)
    }

    private var rowHeader: some View {
        HStack(spacing: 10) {
            Text(language.text("项目 / 机器", "Project / Machine")).frame(maxWidth: .infinity, alignment: .leading)
            Text("Token").frame(width: 102, alignment: .trailing)
            Text(language.text("会话 / 请求", "Chats / Requests")).frame(width: 105, alignment: .trailing)
            Text(language.text("缓存命中率", "Cache hit rate")).frame(width: 85, alignment: .trailing)
            Text(language.text("平均速度", "Avg. speed")).frame(width: 90, alignment: .trailing)
            Image(systemName: "chevron.right").hidden()
        }
        .foregroundStyle(.secondary)
        .font(.caption)
    }

    private func row(_ project: AnalysisProject) -> some View {
        let totals = project.totals
        let label = language.projectName(project)
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(label).fontWeight(.medium).help(label)
                Text(source(project)).foregroundStyle(.secondary).font(.caption).help(source(project))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .truncationMode(.middle)
            Text(totals.tokenCountLabel).frame(width: 102, alignment: .trailing)
            Text("\(totals.sessions.formatted()) / \(totals.requests.formatted())")
                .frame(width: 105, alignment: .trailing)
            Text(totals.cacheLabel).frame(width: 85, alignment: .trailing)
            Text(totals.speedLabel).frame(width: 90, alignment: .trailing)
            Image(systemName: "chevron.right").foregroundStyle(.secondary).font(.caption)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.78)
        .contentShape(Rectangle())
    }

    private func detail(_ project: AnalysisProject) -> some View {
        VStack(spacing: 14) {
            HStack {
                Button {
                    selectedID = nil
                } label: {
                    Label(language.text("项目列表", "All projects"), systemImage: "chevron.left")
                }
                Text(language.projectName(project)).font(.headline).lineLimit(1).truncationMode(.middle)
                Text(source(project)).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Text(project.totals.tokenCountLabel).font(.headline)
            }
            let period = AnalysisTimeline(buckets: project.buckets, boundaries: boundaries)
            AnalysisTrend(period: period, language: language)
            AnalysisModelTable(models: project.models, language: language)
        }
    }
}

struct AnalysisModelTable: View {
    let models: [AnalysisModel]
    let language: AppLanguage

    var body: some View {
        let total = models.reduce(0) { $0 + $1.totals.tokens }
        VStack(alignment: .leading, spacing: 12) {
            Text(language.text("模型用量与性能", "Model usage and performance"))
                .font(.system(size: 14, weight: .semibold))
            if models.isEmpty {
                Text(language.text("没有可用的模型记录。", "No model records available."))
                    .foregroundStyle(.secondary)
            } else {
                header
                ForEach(models) { model in
                    Divider()
                    row(model, total: total)
                }
                Divider()
                Text(language.text(
                    "速度按生成时长加权，首 Token 延迟取平均值。下方数量为各自的有效样本数。无法确认模型归属或没有可用样本时显示 —。",
                    "Speed is weighted by generation time. First token shows mean latency. Counts below each value are measured samples. A dash means no attributable samples."
                ))
                .foregroundStyle(.secondary)
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .analysisTile()
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text(language.text("模型", "Model")).frame(maxWidth: .infinity, alignment: .leading)
            Text(language.text("Token / 占比", "Tokens / share")).frame(width: 100, alignment: .trailing)
            Text(language.text("请求数", "Requests")).frame(width: 65, alignment: .trailing)
            Text(language.text("缓存命中率", "Cache hit rate")).frame(width: 82, alignment: .trailing)
            Text(language.text("平均速度", "Avg. speed")).frame(width: 95, alignment: .trailing)
            Text(language.text("首 Token 延迟", "First token")).frame(width: 92, alignment: .trailing)
        }
        .foregroundStyle(.secondary)
        .font(.caption)
    }

    private func row(_ model: AnalysisModel, total: Int) -> some View {
        let label = language.modelName(model.name)
        let totals = model.totals
        let firstToken = totals.ttftMs.map { String(format: "%.2f s", $0 / 1000) } ?? "—"
        return HStack(spacing: 10) {
            Text(label)
                .fontWeight(.medium)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(label)
            VStack(alignment: .trailing, spacing: 2) {
                Text(totals.tokenCountLabel)
                if total > 0 && totals.requests > 0 {
                    Text(totals.fraction(of: total).formatted(.percent.precision(.fractionLength(1))))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 100, alignment: .trailing)
            Text(totals.requests.formatted()).frame(width: 65, alignment: .trailing)
            Text(totals.cacheLabel).frame(width: 82, alignment: .trailing)
            measurement(totals.speedLabel, count: totals.samples).frame(width: 95, alignment: .trailing)
            measurement(firstToken, count: totals.ttftSamples).frame(width: 92, alignment: .trailing)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.78)
    }

    private func measurement(_ value: String, count: Int) -> some View {
        VStack(alignment: .trailing, spacing: 2) {
            Text(value)
            if count > 0 {
                Text(language.text("\(count.formatted()) 条", "n = \(count.formatted())"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
