#if os(iOS)
import NOOPExtras
import SwiftUI

/// Daily targets. Empty kcal clears them; empty carbs or fat leaves that one out.
struct TargetsForm: View {
    @EnvironmentObject private var model: ExtrasApp
    @Environment(\.dismiss) private var dismiss
    @State private var kcal = ""
    @State private var protein = ""
    @State private var carbs = ""
    @State private var fat = ""

    var body: some View {
        Form {
            Section {
                field("Calories", "kcal", $kcal).accessibilityIdentifier("target-kcal")
                field("Protein", "g", $protein).accessibilityIdentifier("target-protein")
            }
            .listRowBackground(Color.surface)
            Section {
                field("Carbs", "g", $carbs)
                field("Fat", "g", $fat)
            } header: { Text("Optional").textCase(nil) }
            .listRowBackground(Color.surface)
        }
        .logList()
        .navigationTitle("Daily targets")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    model.setTargets(kcal: parseNumber(kcal) ?? 0, proteinG: parseNumber(protein) ?? 0,
                                     carbsG: parseNumber(carbs) ?? 0, fatG: parseNumber(fat) ?? 0)
                    dismiss()
                }
                .accessibilityIdentifier("targets-save")
            }
        }
        .onAppear {
            guard let t = model.targets, t.kcal > 0 else { return }
            kcal = text(t.kcal); protein = text(t.proteinG)
            carbs = t.carbsG > 0 ? text(t.carbsG) : ""
            fat = t.fatG > 0 ? text(t.fatG) : ""
        }
    }

    private func text(_ v: Double) -> String { v.formatted(.number.grouping(.never).precision(.fractionLength(0...1))) }

    private func field(_ title: String, _ unit: String, _ value: Binding<String>) -> some View {
        LabeledContent(title) {
            HStack(spacing: 4) {
                TextField("0", text: value).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                Text(unit).foregroundStyle(.secondary)
            }
        }
    }
}

/// A typed amount; a comma counts as the decimal separator. Nil for empty or negative.
func parseNumber(_ text: String) -> Double? {
    guard let v = Double(text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")), v >= 0 else { return nil }
    return v
}
#endif
