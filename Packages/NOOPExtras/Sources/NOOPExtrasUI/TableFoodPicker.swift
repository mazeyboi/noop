#if os(iOS)
import NOOPExtras
import SwiftUI

struct TableFoodPicker: View {
    let item: EntryItem
    let done: (EntryItem?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var searched = ""
    @State private var foods: [Food] = []
    @State private var gramsText = ""

    private var validGrams: Double? {
        guard let grams = item.grams, grams > 0, grams <= 10_000 else { return nil }
        return grams
    }

    private var matches: [EntryItem] {
        var weighed = item
        weighed.grams = validGrams ?? Double(gramsText.replacingOccurrences(of: ",", with: "."))
        return foods.compactMap { weighed.usingFood($0) }
    }

    var body: some View {
        let matches = self.matches
        NavigationStack {
            List {
                Section {
                    if let grams = validGrams {
                        LabeledContent("Portion", value: "\(grams.formatted(.number.precision(.fractionLength(0...1)))) g")
                            .accessibilityIdentifier("table-portion")
                    } else {
                        TextField("Portion in grams", text: $gramsText)
                            .keyboardType(.decimalPad)
                    }
                    TextField("Search food table", text: $query)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                }
                .listRowBackground(Color.surface)
                if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Section(header: Text("Food table matches").textCase(nil)) {
                        if searched != query {
                            ProgressView()
                        } else if foods.isEmpty {
                            Text("No matches. Try another name.").foregroundStyle(.secondary)
                        } else if matches.isEmpty {
                            Text("Enter a valid portion to choose a food.").foregroundStyle(.secondary)
                        } else {
                            ForEach(matches, id: \.foodId) { match in
                                Button {
                                    done(match)
                                    dismiss()
                                } label: {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(match.name)
                                        Text("\(match.nutrients.kcal.formatted(.number.precision(.fractionLength(0)))) kcal for this portion")
                                            .font(.subheadline)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .accessibilityIdentifier("table-food-\(match.foodId ?? "")")
                            }
                        }
                    }
                    .listRowBackground(Color.surface)
                }
                Section {
                    Button("Remove from meal", role: .destructive) {
                        done(nil)
                        dismiss()
                    }
                }
                .listRowBackground(Color.surface)
            }
            .logList()
            .navigationTitle(item.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .task(id: query) {
                let search = query
                let results = await Task.detached { GenericFoods.shared.search(search, limit: 20) }.value
                guard !Task.isCancelled else { return }
                foods = results
                searched = search
            }
        }
    }
}
#endif
