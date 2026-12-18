import SwiftUI

@main
struct TrendPlotTests {
    @MainActor
    static func main() {
        for peak in [0, 1, 7, 1_000, 999_999, 1_000_001, Int.max] {
            let axis = TrendAxis.tokens(peak: peak)
            precondition(axis.maximum > 0 && axis.maximum >= Double(peak))
            precondition(axis.ticks.first == 0 && axis.ticks.last == axis.maximum)
            let labels = axis.ticks.map(axis.label)
            precondition(labels.allSatisfy { $0.hasSuffix("K") })
            precondition(Set(labels).count == labels.count)
        }

        let width: CGFloat = 240
        let empty = TrendTimeline(timestamps: [], width: width)
        precondition(empty.nearest(to: 0) == nil)
        let hour = 3_600
        let single = TrendTimeline(timestamps: [hour], width: width)
        precondition(single.position(at: hour) == width / 2)
        precondition(single.nearest(to: width) == hour)

        // The missing hours must not shift the middle point to the centre.
        let timeline = TrendTimeline(timestamps: [0, hour, 4 * hour], width: width)
        precondition(timeline.position(at: hour) == width / 4)
        precondition(timeline.nearest(to: width * 0.7) == 4 * hour)

        let cached = TrendLine<UsageBucket>(name: "缓存复用", color: .green) { $0.cached.map(Double.init) }
        func trend(_ buckets: [UsageBucket]) -> TrendPlot<UsageBucket> {
            TrendPlot(samples: buckets, time: \.at, timeLabel: { "\($0.at / hour):00" },
                      lines: [cached], axis: .tokens(peak: 1_000), hovered: .constant(nil))
        }
        let missing = UsageBucket(at: 0, input: 1_000, output: 50, cached: nil, utcOffsetSeconds: nil)
        let zero = UsageBucket(at: hour, input: 1_000, output: 50, cached: 0, utcOffsetSeconds: nil)
        let descriptor = trend([missing, zero]).makeChartDescriptor()
        precondition(descriptor.series.first?.dataPoints.count == 1)
        trend([missing]).updateChartDescriptor(descriptor)
        precondition(descriptor.series.first?.dataPoints.isEmpty == true)
        print("Trend scale, hover selection and accessible chart updates passed")
    }
}
