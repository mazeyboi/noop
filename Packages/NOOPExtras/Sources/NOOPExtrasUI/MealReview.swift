#if os(iOS)
import NOOPExtras
import SwiftUI
import UIKit

/// The estimate, item by item. Change a weight and its numbers follow. "Log it" is the approval.
struct MealReview: View {
    @EnvironmentObject private var model: ExtrasApp
    @Environment(\.dismiss) private var dismiss
    @State private var entry: FoodEntry
    private let original: FoodEntry
    @State private var problem: String?
    @State private var editing: EntryItem?
    @State private var matching: EntryItem?
    @State private var confirmDelete = false

    init(entry: FoodEntry) {
        _entry = State(initialValue: entry)
        original = entry
    }

    private var isDraft: Bool { entry.status != .logged }
    private var canSave: Bool {
        isDraft ? entry.canConfirmTableDraft : !entry.items.isEmpty && entry.items.allSatisfy(\.isValidPortion)
    }

    var body: some View {
        NavigationStack {
            List {
                if let photo = model.photo(for: entry) {
                    Image(uiImage: photo).resizable().scaledToFill().frame(height: 180).frame(maxWidth: .infinity).clipped()
                        .listRowInsets(EdgeInsets())
                }
                Section {
                    ForEach(entry.items) { item in
                        let needsMatch = isDraft && !item.hasTableNutrition
                        HStack {
                            Button {
                                if needsMatch { matching = item } else { editing = item }
                            } label: {
                                itemRow(item, needsMatch: needsMatch)
                            }
                            .accessibilityIdentifier(needsMatch ? "match-\(item.name)" : "food-item-\(item.id)")
                            if needsMatch {
                                Button("Find") { matching = item }
                                    .foregroundStyle(Color.logAccent).fontWeight(.semibold).lineLimit(1).fixedSize()
                                    .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                                    .accessibilityIdentifier("find-\(item.name)")
                                Button("Remove", role: .destructive) { entry.items.removeAll { $0.id == item.id } }
                                    .lineLimit(1).fixedSize()
                                    .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                                    .padding(.leading, 16)
                                    .accessibilityIdentifier("remove-\(item.name)")
                            }
                        }
                        .buttonStyle(.borderless)
                    }
                    .onDelete { entry.items.remove(atOffsets: $0) }
                } header: {
                    if !entry.items.isEmpty { Text(isDraft ? "Foods in this photo" : "Tap a food to change its weight").textCase(nil) }
                } footer: {
                    if isDraft && !canSave {
                        let unmatched = entry.items.filter { !$0.hasTableNutrition }
                        let counted = Int(entry.items.filter(\.hasTableNutrition).map(\.nutrients.kcal).reduce(0, +).rounded())
                        VStack(alignment: .leading, spacing: 4) {
                            if entry.items.isEmpty { Text("Keep at least one matched food to log this meal.") }
                            if !unmatched.isEmpty && unmatched.count < entry.items.count {
                                Text("Counted so far: \(counted) kcal. \(unmatched.map(\.name).joined(separator: ", ")) \(unmatched.count == 1 ? "is" : "are") not counted.")
                            }
                        }
                    } else if !entry.items.isEmpty {
                        let t = entry.totals
                        Text("\(Int(t.kcal.rounded())) kcal, \(Int(t.proteinG.rounded())) g protein, \(Int(t.carbsG.rounded())) g carbs, \(Int(t.fatG.rounded())) g fat")
                    }
                }
                .listRowBackground(Color.surface)
                Section {
                    DatePicker("Eaten", selection: $entry.at, in: ...Date())
                        .onChange(of: entry.at) { _, at in entry.meal = MealType.suggested(for: at) }
                    Picker("Meal", selection: $entry.meal) {
                        ForEach(MealType.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.menu)
                }
                .listRowBackground(Color.surface)
                if let problem { Text(problem).foregroundStyle(.red) }
                Section { Button("Delete this meal", role: .destructive) { confirmDelete = true } }
                .listRowBackground(Color.surface)
            }
            .logList()
            .tint(.primary)
            .navigationTitle(isDraft ? "Is this right?" : entry.meal.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(entry != original ? "Cancel" : isDraft ? "Save for later" : "Close") { dismiss() }
                        .accessibilityIdentifier("review-later")
                }
            }
            .interactiveDismissDisabled(entry != original)
            .confirmationDialog("Delete this meal?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) { model.deleteFood(entry); dismiss() }
            } message: { Text("It is removed here and in Soma.") }
            .safeAreaInset(edge: .bottom) {
                if isDraft || entry != original {
                    logButton
                        .controlSize(.large)
                        .disabled(!canSave).padding()
                        .accessibilityIdentifier("log-it")
                        .background(.bar)   // opaque, so rows scroll under it and end above it
                }
            }
            .sheet(item: $editing) { item in
                let replace = { (changed: EntryItem) in
                    if let i = entry.items.firstIndex(where: { $0.id == item.id }) { entry.items[i] = changed }
                }
                if entry.method == .quick_add && item.grams == nil {
                    // No grams to scale: fix the kcal and macros themselves.
                    QuickAddSheet(meal: entry.meal, item: item, save: replace).presentationDetents([.medium, .large])
                } else {
                    GramsEditor(item: item, done: replace).presentationDetents([.height(240)])
                }
            }
            .sheet(item: $matching) { item in
                TableFoodPicker(item: item) { replacement in
                    guard let index = entry.items.firstIndex(where: { $0.id == item.id }) else { return }
                    if let replacement { entry.items[index] = replacement }
                    else { entry.items.remove(at: index) }
                }
            }
        }
    }

    /// Enabled: accent with dark text. Disabled: a plain button whose label says why (never dark text on a dark fill).
    @ViewBuilder private var logButton: some View {
        if canSave {
            Button { save() } label: { Text(isDraft ? "Log it" : "Save").frame(maxWidth: .infinity).foregroundStyle(Color.onAccent) }
                .buttonStyle(.borderedProminent).tint(.logAccent)
        } else {
            let unmatched = entry.items.filter { !$0.hasTableNutrition }.count
            let why: LocalizedStringKey = !isDraft ? "Save" : entry.items.isEmpty ? "Add a food to log" :
                unmatched == 1 ? "Match or remove 1 food" : "Match or remove \(unmatched) foods"
            Button { save() } label: { Text(why).frame(maxWidth: .infinity).foregroundStyle(.secondary) }
                .buttonStyle(.borderedProminent).tint(.surface)
        }
    }

    @ViewBuilder private func itemRow(_ item: EntryItem, needsMatch: Bool) -> some View {
        if isDraft {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.name)
                    if needsMatch {
                        Text("Nutrition unknown").foregroundStyle(.secondary).font(.subheadline)
                    }
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 3) {
                    if let grams = item.grams, grams.isFinite {
                        Text("\(grams.formatted(.number.precision(.fractionLength(0...1)))) g")
                            .foregroundStyle(.secondary).monospacedDigit()
                    }
                    if !needsMatch {
                        Text("\(item.nutrients.kcal.formatted(.number.precision(.fractionLength(0)))) kcal")
                            .monospacedDigit()
                    }
                }
            }
        } else {
            HStack {
                Text(item.name)
                Spacer()
                Text(item.grams.map { "\(Int($0.rounded())) g" } ?? "").foregroundStyle(.secondary).monospacedDigit()
                Text("\(Int(item.nutrients.kcal.rounded())) kcal").monospacedDigit().frame(minWidth: 70, alignment: .trailing)
            }
        }
    }

    private func save() {
        if let why = model.confirm(entry, original: original) { problem = why } else { dismiss() }
    }
}

/// A new weight scales every number of the food with it.
struct GramsEditor: View {
    let item: EntryItem
    let done: (EntryItem) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @FocusState private var focused: Bool
    /// Read from the text on every keystroke: a decimal pad has no Return to commit a number field.
    private var grams: Double { Double(text.replacingOccurrences(of: ",", with: ".")) ?? 0 }

    init(item: EntryItem, done: @escaping (EntryItem) -> Void) {
        self.item = item
        self.done = done
        _text = State(initialValue: item.grams.map { $0.formatted(.number.grouping(.never)) } ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                HStack {
                    TextField("Weight", text: $text).keyboardType(.decimalPad).focused($focused)
                        .replacesOnTyping()
                    Text("g").foregroundStyle(.secondary)
                }
                if let adjusted = item.portion(grams: grams) {
                    Text("\(Int(adjusted.nutrients.kcal.rounded())) kcal").foregroundStyle(.secondary)
                }
            }
            .logList()
            .navigationTitle(item.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        guard let changed = editedItem else { return }
                        done(changed)
                        dismiss()
                    }
                    .disabled(editedItem == nil)
                }
            }
            .onAppear { focused = true }
        }
    }

    private var editedItem: EntryItem? {
        if let old = item.grams, old > 0 { return item.portion(grams: grams) }
        var changed = item
        changed.grams = grams
        return changed.isValidPortion ? changed : nil
    }
}
#endif
