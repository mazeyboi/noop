#if os(iOS)
import NOOPExtras
import PhotosUI
import StrandDesign
import SwiftUI
import UIKit

/// Camera, then the estimate, then the check: the photo is saved and read as soon as it is taken. Nothing counts
/// before it is confirmed.
struct PhotoLogView: View {
    @ObservedObject private var app = ExtrasApp.shared
    @Environment(\.dismiss) private var dismiss
    @State private var image: UIImage?
    /// The camera is the first thing shown, with nothing before it. Cancelling it shows the other ways to log.
    @State private var showCamera = UIImagePickerController.isSourceTypeAvailable(.camera)
    @State private var pickerItem: PhotosPickerItem?
    @State private var result: FoodEntry?
    @State private var problem: String?
    @State private var other: FoodSheet?

    private var hasCamera: Bool { UIImagePickerController.isSourceTypeAvailable(.camera) }

    var body: some View {
        if let result {
            EntryEditView(entry: result)
        } else if let other {
            other.screen
        } else if showCamera {
            CameraPicker { taken in
                if let taken { image = taken; log(taken) }
                showCamera = false
            }
            .ignoresSafeArea()
            .background(Color.black.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
        } else {
            capture
        }
    }

    private var capture: some View {
        ScrollView {
            VStack(spacing: NoopMetrics.sectionGap) {
                if let image {
                    Image(uiImage: image).resizable().scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                        .accessibilityLabel("Your meal photo")
                    HStack(spacing: 12) {
                        ProgressView()
                        Text(app.provider() == nil ? "Saving…" : "Reading your meal…").font(StrandFont.headline)
                            .foregroundStyle(StrandPalette.textPrimary)
                    }
                    Text("You can close this. The photo is saved and waits in the list.")
                        .font(StrandFont.footnote).foregroundStyle(StrandPalette.textTertiary)
                } else {
                    if let problem { Text(problem).font(StrandFont.subhead).foregroundStyle(StrandPalette.statusCritical) }
                    if hasCamera {
                        NoopButton("Take a photo", systemImage: "camera.fill", kind: .primary, fullWidth: true) { showCamera = true }
                    }
                    PhotosPicker(selection: $pickerItem, matching: .images) {
                        Label("Choose a photo", systemImage: "photo.on.rectangle")
                    }
                    .buttonStyle(NoopButtonStyle(.secondary, fullWidth: true))
                    LogCard(padding: 12) {
                        LogLink(title: "Search for a food", icon: "magnifyingglass") { other = .search }
                        Divider().opacity(0.4)
                        LogLink(title: "Scan a barcode", icon: "barcode.viewfinder") { other = .scan }
                        Divider().opacity(0.4)
                        LogLink(title: "Drinks", icon: "cup.and.saucer") { other = .drinks }
                        Divider().opacity(0.4)
                        LogLink(title: "Saved meals", icon: "star") { other = .savedMeals }
                    }
                }
            }
            .padding(NoopMetrics.screenHPadding)
        }
        .background(StrandPalette.surfaceBase.ignoresSafeArea())
        .navigationTitle("Log food")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        .task(id: pickerItem) {
            guard let item = pickerItem else { return }
            let data = try? await item.loadTransferable(type: Data.self)
            guard !Task.isCancelled else { return }
            if let picked = data.flatMap(UIImage.init(data:)) { image = picked; log(picked) } else { fail("Couldn't read this photo. Choose another.") }
        }
    }

    private func log(_ taken: UIImage) {
        problem = nil
        // Its own task: closing the screen must not stop the photo from being saved and read.
        Task {
            let at = app.logTime
            if let e = await app.logPhoto(taken, hint: "", meal: MealType.suggested(for: at), at: at) {
                if e.deleted { dismiss() } else { result = e }
            } else {
                fail(app.banner ?? "Couldn't save this photo. Try again.")
                app.banner = nil
            }
        }
    }

    private func fail(_ why: String) {
        problem = why
        image = nil
        pickerItem = nil
    }
}

/// UIImagePickerController camera wrapper.
struct CameraPicker: UIViewControllerRepresentable {
    /// The photo, or nil when cancelled.
    let onDone: (UIImage?) -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let p = UIImagePickerController()
        p.sourceType = .camera
        p.delegate = context.coordinator
        return p
    }

    func updateUIViewController(_ vc: UIImagePickerController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker
        init(_ p: CameraPicker) { parent = p }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            parent.onDone(info[.originalImage] as? UIImage)
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.onDone(nil) }
    }
}

/// Check a meal before it counts, or change one that does. Any change marks it `edited`, and edits win over the AI.
struct EntryEditView: View {
    @ObservedObject private var app = ExtrasApp.shared
    @Environment(\.dismiss) private var dismiss
    @State private var entry: FoodEntry
    @State private var original: FoodEntry
    @State private var photo: UIImage?
    @State private var share = 1.0
    @State private var editing: EntryItem?
    @State private var showMore: Bool
    @State private var hint: String
    @State private var working = false
    @State private var problem: String?
    @State private var mealName = ""
    @State private var askMealName = false
    @State private var mealStatus = ""

    init(entry: FoodEntry) {
        _entry = State(initialValue: entry)
        _original = State(initialValue: entry)
        _showMore = State(initialValue: entry.status == .logged)
        _hint = State(initialValue: entry.hint ?? "")
    }

    private var isDraft: Bool { entry.status != .logged }
    private var canSave: Bool { !entry.items.isEmpty && entry.items.allSatisfy(\.isValidPortion) }

    var body: some View {
        ScrollView {
            VStack(spacing: NoopMetrics.sectionGap) {
                if let photo {
                    Image(uiImage: photo).resizable().scaledToFill().frame(height: 200).frame(maxWidth: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                        .accessibilityLabel("Your meal photo")
                }
                if isDraft && !entry.needsReview { unread }
                if !entry.items.isEmpty { total }
                // Items can't hold Soma's totals, so they stay the phone's own and the correction is named here.
                if let soma = original.somaTotals {
                    LogCard {
                        Text("Soma corrected this to \(soma.kcal.kcalText). Saving or deleting it here replaces that correction.")
                            .font(StrandFont.subhead).foregroundStyle(StrandPalette.statusWarning)
                    }
                }
                items
                if let problem { Text(problem).font(StrandFont.subhead).foregroundStyle(StrandPalette.statusCritical) }
                more
            }
            .padding(NoopMetrics.screenHPadding)
        }
        .background(StrandPalette.surfaceBase.ignoresSafeArea())
        .safeAreaInset(edge: .bottom) {
            if isDraft || entry != original {
                NoopButton(isDraft ? "Log this meal" : "Save", systemImage: "checkmark", kind: .primary, fullWidth: true) { save() }
                    .disabled(!canSave || working)
                    .padding(NoopMetrics.screenHPadding)
                    .background(StrandPalette.surfaceBase)
            }
        }
        .navigationTitle(entry.needsReview ? "Is this right?" : "Meal")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button(isDraft ? "Later" : "Close") { dismiss() } } }
        .onAppear { if photo == nil { photo = app.photo(for: entry) } }
        // The photo can be read while this is open, for example right after signing in.
        .onChange(of: app.entries) { _, _ in if isDraft, entry.items.isEmpty, !working { reload() } }
        .sheet(item: $editing) { item in
            NavigationStack {
                ItemEditor(item: item, isNew: !entry.items.contains { $0.id == item.id }) { changed in
                    entry.items.removeAll { $0.id == item.id && changed == nil }
                    guard let changed else { return }
                    if let i = entry.items.firstIndex(where: { $0.id == item.id }) { entry.items[i] = changed }
                    else { entry.items.append(changed) }
                }
            }
            .tint(StrandPalette.accent)
        }
        .alert("Save as a meal", isPresented: $askMealName) {
            TextField("Name", text: $mealName)
            Button("Save") {
                let name = mealName.isEmpty ? entry.title : mealName
                do { try app.store.save(SavedMeal(name: name, items: entry.items)); mealStatus = "Saved as \(name)." }
                catch { mealStatus = "Couldn't save the meal: \(error.localizedDescription)" }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var unread: some View {
        LogCard {
            if app.provider() == nil {
                Text("The photo is saved. Sign in to have it read, or add the food yourself below.")
                    .font(StrandFont.subhead).foregroundStyle(StrandPalette.textPrimary)
                ChatGPTButton()
            } else {
                Text(entry.error ?? "Waiting to be read.").font(StrandFont.subhead).foregroundStyle(StrandPalette.statusWarning)
                if entry.photoId != nil, entry.items.isEmpty {
                    NoopButton(working ? "Reading your meal…" : "Try again", systemImage: "arrow.clockwise",
                               kind: .secondary, fullWidth: true) {
                        work { await app.retry(entry); return nil }
                    }
                    .disabled(working)
                }
            }
        }
    }

    private var total: some View {
        LogCard {
            NutrientSummary(n: entry.totals)
            if isDraft {
                Text("How much did you eat?").font(StrandFont.subhead).foregroundStyle(StrandPalette.textSecondary)
                SegmentedPillControl([0.25, 0.5, 0.75, 1], selection: Binding(get: { share }, set: { new in
                    entry.items = EntryItem.scaled(entry.items, by: new / share)
                    share = new
                }), fillsAvailableWidth: true) { [0.25: "1/4", 0.5: "1/2", 0.75: "3/4"][$0] ?? "All" }
            }
            if isDraft, entry.confidence == .low {
                Label(entry.note ?? "The AI is unsure. Check the food and the weight.", systemImage: "exclamationmark.triangle")
                    .font(StrandFont.footnote).foregroundStyle(StrandPalette.statusWarning)
            }
        }
    }

    private var items: some View {
        VStack(spacing: 8) {
            LogHead("Tap to change").padding(.horizontal, 2)
            LogCard(padding: 14) {
                VStack(spacing: 0) {
                    ForEach(entry.items) { item in
                        Button { editing = item } label: { row(item) }.buttonStyle(LogPressStyle()).padding(.vertical, 8)
                        Divider().opacity(0.4)
                    }
                    LogLink(title: "Add a food", icon: "plus") { editing = EntryItem(name: "", grams: nil, nutrients: .zero) }
                }
            }
        }
    }

    private func row(_ item: EntryItem) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).font(StrandFont.body).foregroundStyle(StrandPalette.textPrimary).lineLimit(2)
                Text(source(item)).font(StrandFont.footnote).foregroundStyle(StrandPalette.textTertiary).lineLimit(1)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                if let grams = item.grams {
                    Text(grams.gramsText).font(StrandFont.number(17)).foregroundStyle(StrandPalette.textPrimary)
                }
                Text(item.nutrients.kcal.kcalText).font(StrandFont.footnote).foregroundStyle(StrandPalette.textSecondary)
            }
            .monospacedDigit()
            if !item.isValidPortion {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(StrandPalette.statusWarning)
                    .accessibilityLabel("Check the name, weight and numbers")
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func source(_ item: EntryItem) -> String {
        switch item.source(food: app.food(id: item.foodId), ai: entry.aiOriginal) {
        case .database(let name): return name
        case .ai: return "AI estimate"
        case .you: return "Your numbers"
        }
    }

    private var more: some View {
        LogCard(padding: 18) {
            DisclosureGroup("More", isExpanded: $showMore) {
                VStack(alignment: .leading, spacing: NoopMetrics.gap) {
                    Picker("Meal", selection: $entry.meal) { ForEach(MealType.allCases) { Text($0.title).tag($0) } }
                        .pickerStyle(.segmented)
                    DatePicker("Time", selection: $entry.at, in: ...max(Date(), original.at))
                    if entry.needsReview, app.provider() != nil {
                        TextField("What did the AI miss? Cooked in butter…", text: $hint, axis: .vertical)
                            .textFieldStyle(.roundedBorder)
                        NoopButton(working ? "Reading your meal…" : "Read it again", systemImage: "arrow.clockwise",
                                   kind: .secondary, fullWidth: true) {
                            work { await app.estimateAgain(entry, hint: hint) }
                        }
                        .disabled(working || hint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    if !isDraft {
                        NoopButton("Save as a meal", systemImage: "star", kind: .secondary, fullWidth: true) { askMealName = true }
                            .disabled(!canSave)
                        if !mealStatus.isEmpty { Text(mealStatus).font(StrandFont.footnote) }
                    }
                    NoopButton(isDraft ? "Discard" : "Delete", systemImage: "trash", kind: .destructive, fullWidth: true) {
                        app.delete(entry)
                        dismiss()
                    }
                    .disabled(working)
                }
                .padding(.top, NoopMetrics.gap)
            }
            .font(StrandFont.body)
            .foregroundStyle(StrandPalette.textPrimary)
        }
    }

    /// Runs one estimate and shows its result. The meal and time chosen here are kept.
    private func work(_ job: @escaping () async -> String?) {
        working = true
        problem = nil
        Task {
            problem = await job()
            if problem == nil { reload() }
            working = false
        }
    }

    private func reload() {
        guard var fresh = try? app.store.entry(id: entry.id) else { return }
        if entry.meal != original.meal { fresh.meal = entry.meal }
        if entry.at != original.at { fresh.at = entry.at }
        original = fresh
        entry = fresh
        share = 1
    }

    private func save() {
        guard canSave else { return }
        do {
            if isDraft {
                guard try app.store.confirmPhoto(entry) else {
                    problem = "This entry changed. Close it and open it again."
                    return
                }
            } else {
                if original.items != entry.items { entry.edited = true }
                try app.store.save(entry)
            }
            app.reload()
            dismiss()
        } catch {
            problem = "Couldn't save this entry. \(error.localizedDescription)"
        }
    }
}

/// One food: its name, weight and numbers. A new weight scales every number with it.
struct ItemEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var item: EntryItem
    /// The portion the numbers belong to, so typing "150" one digit at a time always scales from the same start.
    @State private var base: EntryItem
    @State private var grams: Double
    @State private var showFoods = false
    @State private var problem: String?
    private let isNew: Bool
    /// The changed item, or nil to remove it.
    private let onDone: (EntryItem?) -> Void

    init(item: EntryItem, isNew: Bool, onDone: @escaping (EntryItem?) -> Void) {
        _item = State(initialValue: item)
        _base = State(initialValue: item)
        _grams = State(initialValue: item.grams ?? 0)
        self.isNew = isNew
        self.onDone = onDone
    }

    var body: some View {
        LogForm {
            Section {
                TextField("Name", text: $item.name)
                NumberRow("Weight g", value: $grams)
                Button("Find it in the food table") { showFoods = true }.disabled(grams <= 0)
                if let problem { Text(problem).font(StrandFont.footnote).foregroundStyle(StrandPalette.statusWarning) }
            }
            LogSection("In this portion") {
                number("kcal", \.kcal)
                number("Protein g", \.proteinG)
                number("Carbs g", \.carbsG)
                number("Fat g", \.fatG)
                number("Fibre g", \.fiberG)
                number("Caffeine mg", \.caffeineMg)
                number("Alcohol g", \.alcoholG)
            }
            if !isNew {
                Section { Button("Remove", role: .destructive) { onDone(nil); dismiss() } }
            }
        }
        .navigationTitle(isNew ? "Add a food" : "Change")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { onDone(item); dismiss() }
                    .disabled(!item.isValidPortion || (grams <= 0 && item.grams != nil))
            }
        }
        .onChange(of: grams) { _, g in weigh(g) }
        .sheet(isPresented: $showFoods) {
            NavigationStack {
                FoodSearchView(query: item.name) { food in
                    if let matched = item.usingFood(food) {
                        item = matched
                        base = matched
                        problem = nil
                    } else {
                        problem = "That food doesn't fit this weight. Check it or choose another."
                    }
                }
            }
            .tint(StrandPalette.accent)
        }
    }

    private func weigh(_ g: Double) {
        guard g > 0 else { return }
        if let from = base.grams, from > 0 {
            var scaled = EntryItem.scaled([base], by: g / from)[0]
            scaled.name = item.name
            item = scaled
        }
        item.grams = g
    }

    private func number(_ label: String, _ key: WritableKeyPath<Nutrients, Double>) -> some View {
        NumberRow(label, value: Binding(get: { item.nutrients[keyPath: key] }, set: {
            item.nutrients[keyPath: key] = $0
            base = item
        }))
    }
}

/// A number field that updates its value on every keystroke (a decimal pad has no Return key, and a
/// value-formatted TextField only commits on Return or focus loss, so Save would see the old value).
struct NumberRow: View {
    let label: String
    @Binding var value: Double
    @State private var text = ""
    init(_ label: String, value: Binding<Double>) { self.label = label; self._value = value }
    var body: some View {
        HStack {
            Text(label)
            Spacer()
            TextField("0", text: $text)
                .keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(maxWidth: 110)
        }
        .onAppear { text = NumberInput.text(value) }
        // Compare as displayed text, so showing a rounded value never writes it back (that would mark
        // an AI entry as edited just by opening it).
        .onChange(of: text) { _, t in
            guard let v = t.isEmpty ? 0 : NumberInput.parse(t) else {
                text = NumberInput.text(value)
                return
            }
            if NumberInput.text(v) != NumberInput.text(value) { value = v }
        }
        .onChange(of: value) { _, v in
            if NumberInput.text(v) != NumberInput.text(NumberInput.parse(text) ?? 0) { text = NumberInput.text(v) }
        }
    }
}

struct NutrientSummary: View {
    let n: Nutrients
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(n.kcal.kcalText).font(StrandFont.rounded(28)).foregroundStyle(StrandPalette.textPrimary)
            Text("Protein \(n.proteinG.gramsText) · Carbs \(n.carbsG.gramsText) · Fat \(n.fatG.gramsText)")
                .font(StrandFont.subhead).foregroundStyle(StrandPalette.textSecondary)
            if n.caffeineMg > 0 || n.alcoholG > 0 {
                Text([n.caffeineMg > 0 ? "Caffeine \(Int(n.caffeineMg)) mg" : nil, n.alcoholG > 0 ? "Alcohol \(n.alcoholG.gramsText)" : nil]
                    .compactMap { $0 }.joined(separator: " · ")).font(StrandFont.subhead).foregroundStyle(StrandPalette.textSecondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
#endif
