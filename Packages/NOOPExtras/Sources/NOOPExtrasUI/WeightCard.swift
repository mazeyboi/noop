#if os(iOS)
import Charts
import NOOPExtras
import SwiftUI

/// Trend weight from the scale via Soma: read-only on the phone. Tap to switch between 30 and 90 days.
struct WeightCard: View {
    let points: [WeightPoint]
    var connected = false
    @State private var ninety = false

    private var shown: [WeightPoint] { Array(points.suffix(ninety ? 90 : 30)) }

    var body: some View {
        if let s = WeightSummary(points: points) {
            Section {
                Button { ninety.toggle() } label: {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(s.latestTrend.formatted(.number.precision(.fractionLength(1))))
                                .font(.title2.weight(.semibold)).monospacedDigit()
                            Text("kg trend").foregroundStyle(.secondary)
                            Spacer()
                            Text("Scale \(s.latestKg.formatted(.number.precision(.fractionLength(1))))")
                                .font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                        }
                        HStack(spacing: 20) {
                            change("7 days", s.change7)
                            change("30 days", s.change30)
                        }
                        chart
                    }
                    .padding(.vertical, 4)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("weight-card")
                .accessibilityHint(ninety ? "Shows 30 days" : "Shows 90 days")
            } header: { Text("Weight").textCase(nil) } footer: {
                Text("From your scale, through Soma. Fix a wrong weigh-in in Soma.")
            }
            .listRowBackground(Color.surface)
        } else if connected {
            Section {
                Text("No weigh-ins yet. Step on your scale; it sends to Soma by itself.").foregroundStyle(.secondary)
                    .accessibilityIdentifier("weight-empty")
            } header: { Text("Weight").textCase(nil) }
            .listRowBackground(Color.surface)
        }
    }

    private var chart: some View {
        let low = (shown.map { min($0.kg, $0.trend) }.min() ?? 0) - 0.5
        let high = (shown.map { max($0.kg, $0.trend) }.max() ?? 0) + 0.5
        return Chart(shown) { p in
            PointMark(x: .value("Day", p.day), y: .value("Scale", p.kg))
                .foregroundStyle(Color.secondary.opacity(0.4)).symbolSize(14)
            LineMark(x: .value("Day", p.day), y: .value("Trend", p.trend))
                .foregroundStyle(Color.measured).lineStyle(StrokeStyle(lineWidth: 2))
                .interpolationMethod(.monotone)
        }
        .chartYScale(domain: low...high)
        .chartXAxis(.hidden)
        .chartYAxis { AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) }
        .frame(height: 110)
        .accessibilityHidden(true)
    }

    private func change(_ label: String, _ value: Double?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value.map { ($0 > 0 ? "+" : $0 < 0 ? "-" : "") + abs($0).formatted(.number.precision(.fractionLength(1))) + " kg" } ?? "-")
                .font(.subheadline).monospacedDigit()
        }
    }
}
#endif
