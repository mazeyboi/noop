#if os(iOS)
import NOOPExtras
import SwiftUI

/// A barcode -> a food typed in earlier, or Open Food Facts -> how much. Without a code it asks for the number first.
/// Unknown product or no energy figure: type the numbers per 100 g, prefilled with the barcode.
struct BarcodeSheet: View {
    @EnvironmentObject private var model: ExtrasApp
    @Environment(\.dismiss) private var dismiss
    let meal: MealType
    var code: String?
    var logged: () -> Void = {}

    private enum Step { case typing, looking(String), found(Food), manual(String, offline: Bool) }
    @State private var step = Step.typing
    @State private var typed = ""
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Group {
                switch step {
                case .typing: typing
                case .looking(let code):
                    VStack(spacing: 12) { ProgressView(); Text(code).font(.footnote).foregroundStyle(.secondary).monospacedDigit() }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .found(let food):
                    AmountScreen(item: food.item(grams: food.servingG ?? 100), portion: Portion(food)) { item in
                        if model.add(item, meal: meal, method: .barcode) { finish() }
                    }
                case .manual(let code, let offline): ManualFoodStep(barcode: code, offline: offline, meal: meal, done: finish)
                }
            }
            .logList()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .task { if let code { await look(up: code) } else { focused = true } }
    }

    private var title: String { if case .found(let food) = step { food.name } else { "Barcode" } }

    private var typing: some View {
        Form {
            Section {
                TextField("Barcode number", text: $typed).keyboardType(.numberPad).focused($focused)
                    .accessibilityIdentifier("barcode-field")
            }
            .listRowBackground(Color.surface)
            Section {
                Button("Look up") { Task { await look(up: typed) } }
                    .disabled(typed.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .listRowBackground(Color.surface)
        }
        .scrollContentBackground(.hidden)
    }

    private func look(up raw: String) async {
        let code = raw.trimmingCharacters(in: .whitespaces)
        guard !code.isEmpty else { return }
        step = .looking(code)
        let r = await model.lookupBarcode(code)
        if let food = r.food { step = .found(food) } else { step = .manual(code, offline: r.offline) }
    }

    private func finish() {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        dismiss()
        logged()
    }
}

private struct ManualFoodStep: View {
    @EnvironmentObject private var model: ExtrasApp
    let barcode: String
    let offline: Bool
    let meal: MealType
    let done: () -> Void
    @State private var name = ""
    @State private var kcal = ""
    @State private var protein = ""
    @State private var carbs = ""
    @State private var fat = ""
    @State private var gramsText = "100"

    private var grams: Double? { parseNumber(gramsText).flatMap { $0 > 0 && $0 <= 10_000 ? $0 : nil } }
    private var food: Food? {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty, let k = parseNumber(kcal), k >= 0 else { return nil }
        return Food(name: name.trimmingCharacters(in: .whitespaces), barcode: barcode, source: .custom,
                    per100: Nutrients(kcal: k, proteinG: parseNumber(protein) ?? 0, carbsG: parseNumber(carbs) ?? 0,
                                      fatG: parseNumber(fat) ?? 0))
    }

    var body: some View {
        Form {
            Section {
                Text(offline ? "Couldn't reach Open Food Facts. Type the numbers from the package."
                             : "No nutrition found for this barcode. Type the numbers from the package.")
                    .foregroundStyle(.secondary)
                LabeledContent("Barcode", value: barcode)
                TextField("Name", text: $name).accessibilityIdentifier("barcode-name")
            }
            .listRowBackground(Color.surface)
            Section("Per 100 g") {
                field("Calories", "kcal", $kcal, "barcode-kcal")
                field("Protein", "g", $protein, "")
                field("Carbs", "g", $carbs, "")
                field("Fat", "g", $fat, "")
            }
            .listRowBackground(Color.surface)
            Section { field("Portion", "g", $gramsText, "") }.listRowBackground(Color.surface)
            Section {
                Button("Add") {
                    if let food, let grams, model.saveCustomFood(food), model.add(food, grams: grams, meal: meal, method: .barcode) { done() }
                }
                .disabled(food == nil || grams == nil).accessibilityIdentifier("barcode-manual-add")
            }
            .listRowBackground(Color.surface)
        }
        .scrollContentBackground(.hidden)
    }

    private func field(_ title: String, _ unit: String, _ value: Binding<String>, _ id: String) -> some View {
        LabeledContent(title) {
            HStack(spacing: 4) {
                TextField("0", text: value).keyboardType(.decimalPad).multilineTextAlignment(.trailing).accessibilityIdentifier(id)
                Text(unit).foregroundStyle(.secondary)
            }
        }
    }
}

#endif
