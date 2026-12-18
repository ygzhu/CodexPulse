import Accessibility
import SwiftUI

func tokenCount(_ tokens: Int) -> String {
    tokenLabel(Double(tokens))
}

private func tokenLabel(_ tokens: Double) -> String {
    (tokens / 1_000).formatted(.number.precision(.fractionLength(0...3))) + "K"
}

struct TrendAxis {
    let title: String
    let maximum: Double
    let ticks: [Double]
    let label: (Double) -> String

    static func quota(in language: AppLanguage) -> TrendAxis {
        TrendAxis(title: language.text("剩余额度", "Quota left"), maximum: 100, ticks: []) {
            String(format: "%.1f%%", $0)
        }
    }

    static func tokens(peak: Int) -> TrendAxis {
        // Round up to whole tokens and fit at most three intervals in the small panel.
        let minimumStep = max(1, Double(peak) / 3)
        let magnitude = pow(10, floor(log10(minimumStep)))
        let steps = [magnitude, 2 * magnitude, 5 * magnitude]
        let step = steps.first { $0 >= minimumStep } ?? 10 * magnitude
        let intervals = max(1, Int(ceil(Double(peak) / step)))
        let ticks = (0...intervals).map { Double($0) * step }
        return TrendAxis(title: "Token", maximum: Double(intervals) * step, ticks: ticks, label: tokenLabel)
    }
}

struct TrendTimeline {
    let timestamps: [Int]
    let width: CGFloat

    func position(at timestamp: Int) -> CGFloat {
        guard let first = timestamps.first, let last = timestamps.last, first != last else {
            return width / 2
        }
        return width * (CGFloat(timestamp) - CGFloat(first)) / (CGFloat(last) - CGFloat(first))
    }

    func nearest(to x: CGFloat) -> Int? {
        timestamps.min { earlier, later in
            abs(position(at: earlier) - x) < abs(position(at: later) - x)
        }
    }
}

struct TrendLine<Sample> {
    let name: String
    let color: Color
    let value: (Sample) -> Double?
}

struct TrendPlot<Sample>: View, AXChartDescriptorRepresentable {
    let samples: [Sample]
    let time: KeyPath<Sample, Int>
    let timeLabel: (Sample) -> String
    let lines: [TrendLine<Sample>]
    let axis: TrendAxis
    @Binding var hovered: Int?
    var language: AppLanguage = .chinese

    var body: some View {
        HStack(spacing: 5) {
            if !axis.ticks.isEmpty {
                VStack(alignment: .trailing, spacing: 0) {
                    ForEach(axis.ticks.reversed(), id: \.self) { tick in
                        Text(axis.label(tick))
                        if tick > 0 { Spacer(minLength: 0) }
                    }
                }
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: true, vertical: false)
                // Centre the first and last labels on the edges of the plot.
                .padding(.vertical, -6)
            }
            GeometryReader { geometry in
                let size = geometry.size
                let timeline = TrendTimeline(timestamps: samples.map { $0[keyPath: time] }, width: size.width)
                ZStack {
                    Path { grid in
                        for tick in axis.ticks {
                            let y = size.height * (1 - tick / axis.maximum)
                            grid.move(to: CGPoint(x: 0, y: y))
                            grid.addLine(to: CGPoint(x: size.width, y: y))
                        }
                    }
                    .stroke(.secondary.opacity(0.25), lineWidth: 0.7)
                    if let hovered, timeline.timestamps.contains(hovered) {
                        let x = timeline.position(at: hovered)
                        Path { rule in
                            rule.move(to: CGPoint(x: x, y: 0))
                            rule.addLine(to: CGPoint(x: x, y: size.height))
                        }
                        .stroke(.secondary.opacity(0.45), lineWidth: 1)
                    }
                    ForEach(lines, id: \.name) { line in
                        plot(line, timeline: timeline, height: size.height)
                    }
                }
                .frame(width: size.width, height: size.height)
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let location): hovered = timeline.nearest(to: location.x)
                    case .ended: hovered = nil
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(axis.title)
        .accessibilityChartDescriptor(self)
    }

    private func plot(_ line: TrendLine<Sample>, timeline: TrendTimeline, height: CGFloat) -> some View {
        var path = Path()
        var markers = Path()
        var connected = false
        for sample in samples {
            guard let value = line.value(sample) else {
                connected = false
                continue
            }
            let timestamp = sample[keyPath: time]
            let point = CGPoint(x: timeline.position(at: timestamp), y: height * (1 - value / axis.maximum))
            if connected {
                path.addLine(to: point)
            } else {
                path.move(to: point)
            }
            connected = true
            let radius: CGFloat = timestamp == hovered ? 3.5 : 1.8
            markers.addEllipse(in: CGRect(x: point.x - radius, y: point.y - radius,
                                          width: radius * 2, height: radius * 2))
        }
        return ZStack {
            path.stroke(line.color, style: StrokeStyle(lineWidth: 1.8, lineJoin: .round))
            markers.fill(line.color)
        }
    }

    func makeChartDescriptor() -> AXChartDescriptor {
        // Several samples can have the same minute label. Keep their actual times distinct.
        let times = samples.map { Double($0[keyPath: time]) }
        let labels = samples.map(timeLabel)
        let first = times.first ?? 0
        let last = max(times.last ?? first, first + 1)
        let dates = AXNumericDataAxisDescriptor(title: language.text("时间", "Time"), range: first...last, gridlinePositions: []) { value in
            let nearest = times.indices.min { earlier, later in
                abs(times[earlier] - value) < abs(times[later] - value)
            }
            return nearest.map { labels[$0] } ?? ""
        }
        let values = AXNumericDataAxisDescriptor(title: axis.title, range: 0...axis.maximum,
                                                 gridlinePositions: axis.ticks, valueDescriptionProvider: axis.label)
        let series = lines.map { line in
            let points = zip(samples, times).compactMap { sample, date -> AXDataPoint? in
                guard let value = line.value(sample) else { return nil }
                return AXDataPoint(x: date, y: value)
            }
            return AXDataSeriesDescriptor(name: line.name, isContinuous: true, dataPoints: points)
        }
        return AXChartDescriptor(title: axis.title, xAxis: dates, yAxis: values, series: series)
    }

    func updateChartDescriptor(_ descriptor: AXChartDescriptor) {
        let updated = makeChartDescriptor()
        descriptor.title = updated.title
        descriptor.xAxis = updated.xAxis
        descriptor.yAxis = updated.yAxis
        descriptor.series = updated.series
    }
}
