#if os(iOS)
import NOOPExtras
import SwiftUI

/// Soma works out the targets; this sheet only shows last week's check-in. Nothing here is editable, and nothing
/// is red or orange: a target is a number, not a verdict.
struct CheckInSheet: View {
    @EnvironmentObject private var model: ExtrasApp
    @Environment(\.dismiss) private var dismiss
    let coach: Coach

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        if let c = coach.lastCheckin { change(c) } else if let t = coach.targets { kcalLine(t.kcal) }
                        if let t = coach.targets {
                            HStack(alignment: .top, spacing: 16) {
                                macro("Protein", t.protein)
                                macro("Carbs", t.carbs)
                                macro("Fat", t.fat)
                            }
                        }
                        if let reason = coach.lastCheckin?.reason {
                            Text(reason).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("checkin-reason")
                        }
                    }
                    .padding(.vertical, 4)
                }
                .listRowBackground(Color.surface)
                Section {
                    if let burn = coach.expenditure {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Burn about \(wholeNumber(burn.kcal)) kcal/day").monospacedDigit()
                            Text(burn.caption).font(.footnote).foregroundStyle(.secondary)
                            if let n = burn.excludedDays, n > 0 {
                                Text(n == 1 ? "1 day left out: it looked like forgotten food."
                                            : "\(n) days left out: they looked like forgotten food.")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if let goal = coach.goal?.summary { LabeledContent("Weight goal", value: goal) }
                    if let kg = WeightSummary(points: model.weights)?.change7 {
                        LabeledContent("Trend weight this week", value: weightChange(kg)).monospacedDigit()
                    }
                    if let next = coach.nextCheckinDay {
                        LabeledContent("Next check-in", value: next.coachDay())
                    }
                    ChangeGoalRow()
                }
                .listRowBackground(Color.surface)
            }
            .logList()
            .navigationTitle("Weekly check-in")
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) {
                Button { dismiss() } label: {
                    Text("Got it").frame(maxWidth: .infinity).foregroundStyle(Color.onAccent)
                }
                .buttonStyle(.borderedProminent).tint(.logAccent).controlSize(.large)
                .padding()
                .accessibilityIdentifier("checkin-got-it")
            }
            .onDisappear { model.markCheckinSeen() }          // swiping the sheet away counts as seen too
        }
        .presentationDetents([.large])
        .accessibilityIdentifier("checkin-sheet")
    }

    @ViewBuilder private func change(_ c: Coach.CheckIn) -> some View {
        if let before = c.kcalBefore, Int(before) != Int(c.kcal) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("\(wholeNumber(before)) \u{2192} \(wholeNumber(c.kcal))")
                    .font(.largeTitle.weight(.semibold)).monospacedDigit()
                Text("kcal").foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("From \(wholeNumber(before)) to \(wholeNumber(c.kcal)) kilocalories")
        } else {
            kcalLine(c.kcal)
        }
    }

    private func kcalLine(_ kcal: Double) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(wholeNumber(kcal)).font(.largeTitle.weight(.semibold)).monospacedDigit()
            Text("kcal a day").foregroundStyle(.secondary)
        }
    }

    private func macro(_ name: LocalizedStringKey, _ grams: Double) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name).font(.caption).foregroundStyle(.secondary)
            Text("\(wholeNumber(grams)) g").font(.subheadline).monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func weightChange(_ kg: Double) -> String {
        (kg > 0 ? "+" : kg < 0 ? "-" : "") + abs(kg).formatted(.number.precision(.fractionLength(1))) + " kg"
    }
}

/// The goal is set in Soma only. A link when the app knows Soma's address (connected), plain text otherwise.
struct ChangeGoalRow: View {
    @EnvironmentObject private var model: ExtrasApp

    var body: some View {
        if model.hasToken {
            Link(destination: model.settingsURL) {
                HStack {
                    Text(model.coach?.goal == nil ? "Set a goal in Soma" : "Change it in Soma").foregroundStyle(Color.logAccent)
                    Spacer()
                    Image(systemName: "arrow.up.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                .frame(minHeight: 44).contentShape(Rectangle())
            }
            .accessibilityIdentifier("change-goal")
        } else {
            Text(model.coach?.goal == nil ? "Set a goal in Soma" : "Change it in Soma").foregroundStyle(.secondary)
                .accessibilityIdentifier("change-goal")
        }
    }
}

func wholeNumber(_ v: Double) -> String { Int(v.rounded()).formatted() }

extension Date {
    /// "Mon 21 Dec" for a calendar day Soma sent (midnight UTC).
    func coachDay() -> String {
        formatted(Date.FormatStyle(timeZone: TimeZone(identifier: "UTC")!).weekday(.abbreviated).day().month(.abbreviated))
    }
}
#endif
