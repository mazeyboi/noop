#if os(iOS)
import NOOPExtras
import SwiftUI
import UIKit

/// What the Add food sheet asks for once it has closed: another sheet cannot open on top of a closing one.
enum AddFollowUp {
    case photo(UIImage, MealType), library(MealType), barcode(MealType), quick(MealType)
}

/// One place to add food. Search is on top and stays put; the other ways in step aside while you type. Results come as in
/// the good food loggers: what you had before, plain foods, products, then the full tables. "+" adds the portion shown and
/// stays open for the next food; tapping the row changes the amount first.
struct AddFoodHome: View {
    @EnvironmentObject private var model: ExtrasApp
    @Environment(\.dismiss) private var dismiss
    let hasCamera: Bool
    let choose: (AddFollowUp) -> Void
    @State private var meal = MealType.suggested(for: Date())
    @State private var query = ""
    @State private var searched = ""
    @State private var hits = GenericFoods.Hits()
    @State private var before: [EntryItem] = []
    @State private var recent: [FoodEntry] = []
    @State private var history: [FoodEntry] = []
    @State private var amount: Pick?
    @State private var camera: FoodCamera.Mode?
    /// Open Food Facts' answer for `productsFor`; nil until asked, or when it could not be reached.
    @State private var products: [Food]?
    @State private var productsFor: String?
    @State private var asking = false
    @State private var usual: [FoodEntry] = []
    @State private var showAll = false
    /// What was added since the sheet opened.
    @State private var added: [EntryItem] = []
    @FocusState private var typing: Bool

    private struct Pick: Hashable { let item: EntryItem; let portion: Portion? }

    private var searching: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                // Outside the List: the first List section carried a ~100 pt header gap above the picker.
                Picker("Meal", selection: $meal) {
                    ForEach(MealType.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("add-meal")
                .padding(.horizontal, 16)
                .padding(.top, 4)
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                    TextField("Search foods", text: $query)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .submitLabel(.search)
                        .focused($typing)
                        .accessibilityIdentifier("search-field")
                    if !query.isEmpty {
                        Button { query = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).frame(width: 44, height: 44)
                        }
                        .buttonStyle(.plain)
                        .padding(.trailing, -12)
                        .accessibilityLabel("Clear search")
                    }
                }
                .padding(.horizontal, 14).frame(minHeight: 48)
                .background(Color.surface, in: RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal, 16)
                if !searching { HStack(spacing: 10) {
                    if hasCamera { tile("Camera", "camera.fill", id: "add-camera", accent: true) { camera = .photo } }
                    tile("Library", "photo.on.rectangle", id: "add-library") { go(.library(meal)) }
                    tile("Barcode", "barcode.viewfinder", id: "add-barcode") { if hasCamera { camera = .barcode } else { go(.barcode(meal)) } }
                    tile("Quick add", "plus.forwardslash.minus", id: "add-quick") { go(.quick(meal)) }
                }
                .padding(.horizontal, 16) }
                List {
                    if searching { results } else { recents }
                }
                .logList()
                .tint(.primary)
                .listSectionSpacing(.compact)
                .contentMargins(.top, 4, for: .scrollContent)
                .scrollDismissesKeyboard(.immediately)
            }
            .background(Color.logBackground)
            .navigationTitle("Add food")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(added.isEmpty ? "Cancel" : "Done") { dismiss() }.accessibilityIdentifier("add-close") } }
            .safeAreaInset(edge: .bottom, spacing: 0) { addedBar }
            .navigationDestination(item: $amount) { pick in
                AmountScreen(item: pick.item, portion: pick.portion) { chosen in
                    if model.add(chosen, meal: meal) {
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                        if added.isEmpty { dismiss() } else { amount = nil; note(chosen) }   // several foods: stay for the next
                    }
                }
            }
            .fullScreenCover(item: $camera) { mode in
                FoodCamera(meal: meal, photo: { camera = nil; go(.photo($0, meal)) },
                           logged: { camera = nil; dismiss() }, mode: mode)
            }
            .task(id: query) {
                let search = query, history = history
                let (found, eaten) = await Task.detached {
                    let hits = GenericFoods.shared.find(search, limit: 40)
                    return (hits, FoodHistory.matches(search, in: history, ids: Set(hits.common.prefix(8).map(\.id))))
                }.value
                guard !Task.isCancelled else { return }
                before = eaten
                showAll = false
                hits = found
                searched = search
            }
            .onAppear {
                guard history.isEmpty else { return }
                history = model.recent(limit: 500)
                usual = FoodHistory.usual(at: Date(), in: history)
                let shown = Set(usual.map(\.title))
                recent = Array(history.filter { !shown.contains($0.title) }.prefix(30))
            }
        }
    }

    @ViewBuilder private var addedBar: some View {
        if let last = added.last {
            HStack {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.logAccent).accessibilityHidden(true)
                Text(added.count == 1 ? last.name : "\(last.name) and \(added.count - 1) more").lineLimit(1)
                Spacer(minLength: 12)
                Text("\(Int(added.map(\.nutrients.kcal).reduce(0, +).rounded())) kcal").monospacedDigit().foregroundStyle(.secondary)
            }
            .padding(.horizontal, 20).frame(minHeight: 48)
            .background(.bar)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Added \(added.map(\.name).joined(separator: ", "))")
            .accessibilityIdentifier("add-added")
        }
    }

    private func note(_ item: EntryItem) {
        added.append(item)
        query = ""
        typing = true
    }

    private func addNow(_ item: EntryItem) {
        guard model.add(item, meal: meal) else { return }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        note(item)
    }

    private func go(_ next: AddFollowUp) {
        choose(next)
        dismiss()
    }

    private func tile(_ title: LocalizedStringKey, _ icon: String, id: String, accent: Bool = false,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: icon).font(.title2).foregroundStyle(accent ? Color.logAccent : .primary)
                    .frame(height: 30)   // same icon height, so every label sits on one baseline
                Text(title).font(.footnote).lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, minHeight: 76)
            .background(Color.surface, in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }

    @ViewBuilder private var results: some View {
        if searched != query, hits.common.isEmpty, hits.more.isEmpty {
            Section { ProgressView() }.listRowBackground(Color.surface)
        }
        if !before.isEmpty {
            Section(header: Text("You had before").textCase(nil)) {
                ForEach(before) { item in
                    row(item.name, item, "\(Int((item.grams ?? 0).rounded())) g", id: "search-before-\(item.id)",
                        portion: item.foodId.flatMap { GenericFoods.shared.common(id: $0) }.flatMap(Portion.init))
                }
            }
            .listRowBackground(Color.surface)
        }
        // Five plain foods answer most searches; the rest is one tap away.
        let foods = hits.common.isEmpty ? hits.more : hits.common
        let hidden = hits.common.count + hits.more.count - min(foods.count, 5)
        if !foods.isEmpty {
            Section(header: Text("Foods").textCase(nil)) {
                ForEach(showAll ? hits.common + hits.more : Array(foods.prefix(5))) { foodRow($0) }
                if !showAll, hidden > 0 {
                    Button("Show \(hidden) more") { showAll = true }
                        .foregroundStyle(Color.logAccent).frame(minHeight: 44).accessibilityIdentifier("search-more")
                }
            }
            .listRowBackground(Color.surface)
        }
        if productsFor == query {
            Section(header: Text("Products").textCase(nil)) {
                if asking { ProgressView() }
                else if let products {
                    if products.isEmpty { Text("No products found.").foregroundStyle(.secondary) }
                    ForEach(products) { foodRow($0) }
                } else { Text("Couldn't reach Open Food Facts.").foregroundStyle(.secondary) }
            }
            .listRowBackground(Color.surface)
        }
        if productsFor != query {
            Section {
                Button("Search packaged products online") { askProducts() }
                    .foregroundStyle(Color.logAccent).accessibilityIdentifier("search-products")
            } footer: {
                if searched == query, hits.common.isEmpty, hits.more.isEmpty { Text("Not in the food tables.") }
            }
            .listRowBackground(Color.surface)
        }
    }

    private func askProducts() {
        let search = query
        productsFor = search
        asking = true
        Task {
            let found = await model.searchProducts(search)
            guard productsFor == search else { return }   // a newer search took over
            products = found
            asking = false
        }
    }

    /// The numbers of one portion, because that is what is eaten; per 100 g when there is no portion.
    private func foodRow(_ food: Food) -> some View {
        let portion = Portion(food)
        return row(food.displayName, food.item(grams: portion?.grams ?? 100), portion?.name ?? "100 g",
                   id: "search-food-\(food.id)", portion: portion)
    }

    private func row(_ name: String, _ item: EntryItem, _ amountText: String, id: String, portion: Portion?) -> some View {
        let n = item.nutrients
        return HStack(spacing: 8) {
            Button { amount = Pick(item: item, portion: portion) } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).foregroundStyle(.primary).lineLimit(2)
                    Text("\(amountText) \u{00B7} \(Int(n.kcal.rounded())) kcal \u{00B7} \(Int(n.proteinG.rounded())) g protein")
                        .font(.subheadline).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
            }
            .accessibilityIdentifier(id)
            plus("Add \(amountText) of \(name)", id: "plus-\(id)") { addNow(item) }
        }
        .buttonStyle(.borderless)
    }

    private func plus(_ label: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "plus.circle").font(.title2).foregroundStyle(Color.logAccent)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

    @ViewBuilder private var recents: some View {
        if !usual.isEmpty {
            Section(header: Text("Usual at this time").textCase(nil)) { ForEach(usual) { mealRow($0) } }
                .listRowBackground(Color.surface)
        }
        Section {
            if recent.isEmpty, usual.isEmpty { Text("Foods you log show up here, ready to add again.").foregroundStyle(.secondary) }
            ForEach(recent) { mealRow($0) }
        } header: {
            if !recent.isEmpty || usual.isEmpty { Text("Recent").textCase(nil).accessibilityIdentifier("add-recent") }
        }
        .listRowBackground(Color.surface)
    }

    /// One food opens its amount; several foods can only be added again as they were.
    private func mealRow(_ e: FoodEntry) -> some View {
        HStack(spacing: 8) {
            let single = e.items.count == 1 && (e.items[0].grams ?? 0) > 0
            let label = VStack(alignment: .leading, spacing: 2) {
                Text(e.title).foregroundStyle(.primary).lineLimit(2)
                Text(detail(e) + "\(Int(e.totals.kcal.rounded())) kcal").font(.subheadline)
                    .foregroundStyle(.secondary).monospacedDigit()
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            if single {
                Button {
                    amount = Pick(item: e.items[0], portion: e.items[0].foodId.flatMap { GenericFoods.shared.common(id: $0) }.flatMap(Portion.init))
                } label: { label.contentShape(Rectangle()) }
                .accessibilityIdentifier("recent-\(e.id)")
            } else {
                label
            }
            plus("Add \(e.title) to \(meal.title.lowercased())", id: "recent-add-\(e.id)") {
                guard model.relog(e, meal: meal) else { return }
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                added += e.items
            }
        }
        .buttonStyle(.borderless)
    }

    private func detail(_ e: FoodEntry) -> String {
        let grams = e.items.compactMap(\.grams).reduce(0, +)
        return grams > 0 ? "\(Int(grams.rounded())) g \u{00B7} " : ""
    }
}

/// "1 egg", 50 g.
struct Portion: Hashable {
    let name: String
    let grams: Double

    init?(_ food: Food) {
        guard let g = food.servingG, g > 0, g <= 10_000 else { return nil }
        name = food.servingName.flatMap { $0.isEmpty ? nil : $0 } ?? "1 serving"
        grams = g
    }
}

/// How much: a number of portions or grams, with the calories following it.
struct AmountScreen: View {
    let item: EntryItem
    let portion: Portion?
    let add: (EntryItem) -> Void
    @State private var text: String
    @State private var byPortion: Bool
    @FocusState private var focused: Bool

    init(item: EntryItem, portion: Portion? = nil, add: @escaping (EntryItem) -> Void) {
        self.item = item
        self.portion = portion
        self.add = add
        // Whole and half portions are counted; anything else was weighed.
        let count = portion.flatMap { p in item.grams.map { $0 / p.grams } }.flatMap { ($0 * 2).rounded() == $0 * 2 && $0 > 0 ? $0 : nil }
        _byPortion = State(initialValue: count != nil)
        _text = State(initialValue: Self.show(count ?? item.grams ?? 100))
    }

    private static func show(_ v: Double) -> String { v.formatted(.number.grouping(.never).precision(.fractionLength(0...2))) }

    private var grams: Double? {
        parseNumber(text).map { byPortion ? $0 * (portion?.grams ?? 1) : $0 }.flatMap { $0 > 0 && $0 <= 10_000 ? $0 : nil }
    }
    private var scaled: EntryItem? { grams.flatMap { item.portion(grams: $0) } }

    private func gramsText(_ g: Double) -> String { "\(Int(g.rounded())) g" }

    /// The same amount of food in the other measure.
    private func measure(_ portions: Bool) {
        guard portions != byPortion, let portion else { return }
        let now = grams
        byPortion = portions
        if let now { text = Self.show(portions ? now / portion.grams : now) }
    }

    var body: some View {
        Form {
            Section {
                if let portion {
                    Picker("Measure", selection: Binding(get: { byPortion }, set: { measure($0) })) {
                        Text(portion.name).tag(true)
                        Text("Grams").tag(false)
                    }
                    .pickerStyle(.segmented)
                    .listRowSeparator(.hidden)
                    .accessibilityIdentifier("amount-measure")
                }
                LabeledContent("Amount") {
                    HStack(spacing: 4) {
                        TextField("100", text: $text).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                            .focused($focused).replacesOnTyping().accessibilityIdentifier("amount-field")
                        Text(byPortion ? "\u{00D7} \(gramsText(portion?.grams ?? 0))" : "g").foregroundStyle(.secondary)
                    }
                }
                if let scaled {
                    LabeledContent("Calories", value: "\(Int(scaled.nutrients.kcal.rounded())) kcal")
                        .monospacedDigit()
                    // Live with the grams, so the macros are known before it is added.
                    LabeledContent("Protein", value: gramsText(scaled.nutrients.proteinG)).monospacedDigit()
                        .accessibilityIdentifier("amount-protein")
                    LabeledContent("Carbs", value: gramsText(scaled.nutrients.carbsG)).monospacedDigit()
                        .accessibilityIdentifier("amount-carbs")
                    LabeledContent("Fat", value: gramsText(scaled.nutrients.fatG)).monospacedDigit()
                        .accessibilityIdentifier("amount-fat")
                }
            }
            .listRowBackground(Color.surface)
        }
        .logList()
        .navigationTitle(item.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Add") { if let scaled { add(scaled) } }
                    .disabled(scaled == nil)
                    .accessibilityIdentifier("amount-add")
            }
        }
        .onAppear { focused = true }
    }
}

/// Calories first; macros optional and enough on their own (kcal is counted from them); name optional.
/// With `item` it edits a quick add already logged (its kcal and macros, not grams).
struct QuickAddSheet: View {
    @EnvironmentObject private var model: ExtrasApp
    @Environment(\.dismiss) private var dismiss
    let meal: MealType
    let item: EntryItem?
    let save: ((EntryItem) -> Void)?
    @State private var name = ""
    @State private var kcal = ""
    @State private var protein = ""
    @State private var carbs = ""
    @State private var fat = ""
    @FocusState private var focused: Bool

    init(meal: MealType, item: EntryItem? = nil, save: ((EntryItem) -> Void)? = nil) {
        self.meal = meal
        self.item = item
        self.save = save
        func text(_ v: Double?) -> String { (v ?? 0) > 0 ? v!.formatted(.number.grouping(.never)) : "" }
        _name = State(initialValue: item?.name ?? "")
        _kcal = State(initialValue: text(item?.nutrients.kcal))
        _protein = State(initialValue: text(item?.nutrients.proteinG))
        _carbs = State(initialValue: text(item?.nutrients.carbsG))
        _fat = State(initialValue: text(item?.nutrients.fatG))
    }

    private var entered: EntryItem? {
        FoodEntry.quickAdd(name: name, kcal: parseNumber(kcal) ?? 0, proteinG: parseNumber(protein), carbsG: parseNumber(carbs),
                           fatG: parseNumber(fat), at: Date(), meal: meal)?.items.first
    }

    /// Calories empty: show what the macros come to, so it is clear what will be logged.
    private var kcalHint: String {
        guard (parseNumber(kcal) ?? 0) == 0, let kcal = entered?.nutrients.kcal else { return "0" }
        return "\(Int(kcal.rounded()))"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    row("Calories", "kcal", $kcal, placeholder: kcalHint, id: "quick-kcal", focus: $focused)
                    TextField("Name (optional)", text: $name)
                        .textInputAutocapitalization(.sentences)
                        .accessibilityIdentifier("quick-name")
                }
                .listRowBackground(Color.surface)
                Section {
                    row("Protein", "g", $protein, id: "quick-protein")
                    row("Carbs", "g", $carbs, id: "quick-carbs")
                    row("Fat", "g", $fat, id: "quick-fat")
                } header: {
                    Text("Macros (optional)").textCase(nil)
                } footer: {
                    Text("Leave calories empty to count them from the macros.")
                }
                .listRowBackground(Color.surface)
            }
            .logList()
            .navigationTitle(item == nil ? "Quick add to \(meal.title.lowercased())" : "Edit quick add")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(item == nil ? "Add" : "Done") {
                        guard var new = entered else { return }
                        if let item, let save {
                            new.id = item.id
                            save(new)
                            dismiss()
                        } else if model.quickAdd(name: name, kcal: new.nutrients.kcal, proteinG: parseNumber(protein),
                                                 carbsG: parseNumber(carbs), fatG: parseNumber(fat), meal: meal) {
                            UINotificationFeedbackGenerator().notificationOccurred(.success)
                            dismiss()
                        }
                    }
                    .disabled(entered == nil)
                    .accessibilityIdentifier("quick-add")
                }
            }
            .onAppear { focused = true }
        }
    }

    private func row(_ title: String, _ unit: String, _ value: Binding<String>, placeholder: String = "0", id: String,
                     focus: FocusState<Bool>.Binding? = nil) -> some View {
        LabeledContent(title) {
            HStack(spacing: 4) {
                TextField(placeholder, text: value).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                    .accessibilityIdentifier(id)
                    .modifier(OptionalFocus(binding: focus))
                Text(unit).foregroundStyle(.secondary)
            }
        }
    }
}

/// Applies `.focused` only when a binding is given.
private struct OptionalFocus: ViewModifier {
    let binding: FocusState<Bool>.Binding?
    func body(content: Content) -> some View {
        if let binding { content.focused(binding) } else { content }
    }
}
#endif
