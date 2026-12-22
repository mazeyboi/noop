#if os(iOS)
import Charts
import NOOPExtras
import SwiftUI

/// What was measured, and what Soma makes of it. Long trends and correlations are Soma's; here is what matters today.
struct BodyPage<Screen: View>: View {
    @EnvironmentObject private var model: ExtrasApp
    let days: [BodyDay]
    let screen: (NOOPScreen) -> Screen
    let openClassic: () -> Void
    @State private var metric = Metric.recovery
    @State private var checkIn = false

    private enum Metric: String, CaseIterable, Identifiable {
        case recovery = "Recovery", sleep = "Sleep", effort = "Effort", hrv = "HRV"
        var id: String { rawValue }

        func value(_ d: BodyDay) -> Double? {
            switch self {
            case .recovery: d.recovery
            case .sleep: d.sleepMinutes.map { $0 / 60 }
            case .effort: d.effort
            case .hrv: d.hrv
            }
        }

        func text(_ v: Double) -> String {
            switch self {
            case .recovery: "\(Int(v.rounded()))%"
            case .sleep: sleepText(v * 60)
            case .effort: effortText(v)
            case .hrv: "\(Int(v.rounded())) ms"
            }
        }
    }

    var body: some View {
        List {
            lastNight
            activity
            strap
            WeightCard(points: model.weights, connected: model.hasToken)
            InsightsSection()
            targets
            Section {
                Button(action: openClassic) {
                    HStack {
                        Text("Everything else").foregroundStyle(.primary)
                        Spacer()
                        Text("Classic NOOP").foregroundStyle(.secondary)
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary).accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                }
                .accessibilityIdentifier("body-classic")
            }
            .listRowBackground(Color.surface)
        }
        .listSectionSpacing(.compact)
        .tint(.primary)
        .logList()
        .navigationTitle("Body")
        .sheet(isPresented: $checkIn) { if let coach = model.coach { CheckInSheet(coach: coach) } }
    }

    // MARK: strap

    private struct Point: Identifiable { let id: String; let date: Date; let value: Double }

    @ViewBuilder private var strap: some View {
        let points = self.points
        Section {
            Picker("Measure", selection: $metric) {
                ForEach(Metric.allCases) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("body-metric")
            if let last = points.last {
                let average = points.map(\.value).reduce(0, +) / Double(points.count)
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(metric.text(last.value)).font(.title2.weight(.semibold))
                        Text(dayName(last.date)).foregroundStyle(.secondary)
                        Spacer()
                        Text("Average \(metric.text(average))").font(.subheadline).foregroundStyle(.secondary)
                    }
                    .monospacedDigit()
                    .accessibilityElement(children: .combine)
                    chart(points, average: average)
                }
                .padding(.vertical, 4)
            } else {
                Text("No strap data for the last 30 days.").foregroundStyle(.secondary)
            }
        } header: { Text("Strap, last 30 days").textCase(nil) }
        .listRowBackground(Color.surface)
    }

    private var points: [Point] {
        let start = Calendar.current.date(byAdding: .day, value: -29, to: Date()).map(dayKey) ?? ""
        return days.compactMap { d in
            guard d.day >= start, let v = metric.value(d), let date = Self.date(d.day) else { return nil }
            return Point(id: d.day, date: date, value: v)
        }
    }

    private static func date(_ key: String) -> Date? {
        let p = key.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3 else { return nil }
        return Calendar.current.date(from: DateComponents(year: p[0], month: p[1], day: p[2]))
    }

    private func chart(_ points: [Point], average: Double) -> some View {
        Chart {
            ForEach(points) { p in
                BarMark(x: .value("Day", p.date, unit: .day), y: .value(metric.rawValue, p.value), width: .ratio(0.6))
                    .foregroundStyle(p.id == points.last?.id ? Color.measured : Color.measured.opacity(0.45))
                    .cornerRadius(2)
            }
            RuleMark(y: .value("Average", average))
                .foregroundStyle(Color.secondary).lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
        }
        .chartXAxis { AxisMarks(values: .stride(by: .day, count: 7)) { _ in AxisValueLabel(format: .dateTime.day().month(.abbreviated)) } }
        .chartYAxis { AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) }
        .frame(height: 150)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(metric.rawValue) for \(points.count) days, average \(metric.text(average))")
    }

    // MARK: night and day

    @ViewBuilder private var lastNight: some View {
        if let d = days.last(where: { $0.sleepMinutes != nil }) {
            Section(header: Text(d.day == dayKey(Date()) ? "Last night" : "Latest night, \(Self.date(d.day).map(dayName) ?? d.day)").textCase(nil)) {
                NavigationLink { screen(.sleep) } label: {
                    VStack(spacing: 14) {
                        Measures {
                            Measure(label: "Deep", value: d.deep.map(sleepText))
                            Measure(label: "REM", value: d.rem.map(sleepText))
                            Measure(label: "Light", value: d.light.map(sleepText))
                        }
                        Measures {
                            Measure(label: "Resting pulse", value: d.restingHR.map { "\(Int($0.rounded()))" })
                            Measure(label: "HRV", value: d.hrv.map { "\(Int($0.rounded()))" }, unit: "ms")
                            Measure(label: "Breaths/min", value: d.breathing.map { $0.formatted(.number.precision(.fractionLength(1))) })
                        }
                    }
                    .padding(.vertical, 4)
                }
                .accessibilityIdentifier("body-night")
            }
            .listRowBackground(Color.surface)
        }
    }

    private var activity: some View {
        let today = days.last { $0.day == dayKey(Date()) }
        return Section(header: Text("Activity").textCase(nil)) {
            if today?.steps != nil || today?.activeKcal != nil {
                Measures {
                    Measure(label: "Steps today", value: today?.steps.map { wholeNumber(Double($0)) })
                    Measure(label: "Active", value: today?.activeKcal.map(wholeNumber), unit: "kcal")
                }
                .padding(.vertical, 4)
            }
            NavigationLink("Workouts") { screen(.workouts) }.accessibilityIdentifier("body-workouts")
            NavigationLink("Live heart rate") { screen(.live) }.accessibilityIdentifier("body-live")
        }
        .listRowBackground(Color.surface)
    }

    // MARK: targets

    @ViewBuilder private var targets: some View {
        Section(header: Text("Targets").textCase(nil)) {
            if let t = model.coach?.targets {
                Button { checkIn = true } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(wholeNumber(t.kcal)) kcal a day").foregroundStyle(.primary).monospacedDigit()
                            Text(model.coach?.nextCheckinDay.map { "From Soma \u{00B7} next check-in \($0.coachDay())" } ?? "From Soma")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary).accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                }
                .accessibilityIdentifier("soma-targets")
            } else {
                NavigationLink { TargetsForm() } label: {
                    LabeledContent("Daily targets", value: model.targets.flatMap { $0.kcal > 0 ? "\(wholeNumber($0.kcal)) kcal" : nil } ?? "Not set")
                }
                .accessibilityIdentifier("daily-targets")
            }
        }
        .listRowBackground(Color.surface)
    }
}
#endif
