#if os(iOS)
import NOOPExtras
import SwiftUI

/// This week's average intake against targets, what Soma says you burn, and the goal. Read-only; nothing changes on its own.
/// Targets, burn and goal are quiet secondary lines of one size, so the targets are not outshouted by the estimate.
struct InsightsSection: View {
    @EnvironmentObject private var model: ExtrasApp

    private var burnLine: (kcal: Double, caption: String?)? {
        if let e = model.coach?.expenditure { return (e.kcal, e.caption) }
        if model.coach == nil, let e = model.expenditure { return (e.kcal, e.confidence == .low ? "Rough estimate" : nil) }
        return nil
    }

    var body: some View {
        let summary = IntakeSummary(days: model.intake)
        let burn = burnLine
        if summary != nil || burn != nil {
            Section(header: Text("Eating this week").textCase(nil)) {
                VStack(alignment: .leading, spacing: 4) {
                    if let s = summary {
                        Text("Avg \(wholeNumber(s.avgKcal)) kcal \u{00B7} \(wholeNumber(s.avgProtein)) g protein").monospacedDigit()
                    }
                    Group {
                        if let t = model.plan.kcal.target, t > 0 {
                            let p = model.plan.protein.target ?? 0
                            Text("Targets \(wholeNumber(t)) kcal" + (p > 0 ? " \u{00B7} \(wholeNumber(p)) g protein" : ""))
                        }
                        if let burn {
                            Text("Burn about \(wholeNumber(burn.kcal)) kcal/day")
                            if let caption = burn.caption { Text(caption).font(.footnote) }
                        }
                        if model.somaTargets, let goal = model.coach?.goal?.summary { Text(goal) }
                    }
                    .font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                }
                .accessibilityIdentifier("insights")
            }
            .listRowBackground(Color.surface)
        }
    }
}
#endif
