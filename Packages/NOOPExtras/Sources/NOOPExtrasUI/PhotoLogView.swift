#if os(iOS)
import NOOPExtras
import PhotosUI
import StrandDesign
import SwiftUI
import UIKit

/// Save a photo immediately. Both online and deferred estimates require explicit review.
struct PhotoLogView: View {
    @ObservedObject var app = ExtrasApp.shared
    @Environment(\.dismiss) var dismiss
    @State private var image: UIImage?
    @State private var showCamera = false
    @State private var pickerItem: PhotosPickerItem?
    @State private var hint = ""
    @State private var meal = MealType.suggested(for: Date())
    @State private var at = Date()
    @State private var working = false
    @State private var autoOpened = false
    @State private var result: FoodEntry?
    @State private var loadError: String?
    @State private var initialized = false

    var body: some View {
        if let result {
            EntryEditView(entry: result)
        } else {
            capture
        }
    }

    private var capture: some View {
        Form {
            Section {
                if let image {
                    Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 260).frame(maxWidth: .infinity)
                }
                HStack {
                    if UIImagePickerController.isSourceTypeAvailable(.camera) {
                        Button { showCamera = true } label: { Label(image == nil ? "Take photo" : "Retake", systemImage: "camera") }
                            .buttonStyle(.borderless)
                    }
                    Spacer()
                    PhotosPicker(selection: $pickerItem, matching: .images) { Label("Library", systemImage: "photo.on.rectangle") }
                        .buttonStyle(.borderless)
                }
            }
            if let loadError {
                Text(loadError).foregroundStyle(StrandPalette.statusCritical)
            }
            Section("Hint (optional)") {
                TextField("about 200 g rice, cooked in butter, half eaten…", text: $hint, axis: .vertical)
            }
            Section {
                Picker("Meal", selection: $meal) { ForEach(MealType.allCases) { Text($0.title).tag($0) } }
                DatePicker("Time", selection: $at)
            }
            if app.provider() == nil {
                Section {
                    Text("Save the photo and enter amounts yourself, or set up AI in settings to estimate it later.")
                        .font(StrandFont.caption).foregroundStyle(StrandPalette.textSecondary)
                }
            }
            Section {
                Button {
                    guard let image else { return }
                    loadError = nil
                    working = true
                    Task {
                        let e = await app.logPhoto(image, hint: hint, meal: meal, at: at)
                        working = false
                        if let e, !e.deleted {
                            result = e
                        } else {
                            loadError = app.banner ?? "Couldn’t open this photo. Try again."
                        }
                    }
                } label: {
                    HStack {
                        Spacer()
                        if working { ProgressView() }
                        else { Text(app.provider() == nil ? "Save photo" : "Estimate meal") }
                        Spacer()
                    }
                }
                .disabled(image == nil || working)
            } footer: {
                Text(working
                     ? "You can close this screen and review the photo later in the log."
                     : "Your chosen AI provider receives the photo, hint, meal and time. Only confirmed entries count.").font(StrandFont.caption)
            }
        }
        .disabled(working)
        .navigationTitle("Photo")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button(working ? "Close" : "Cancel") { dismiss() } } }
        .fullScreenCover(isPresented: $showCamera) {
            CameraPicker(image: $image).ignoresSafeArea()
                .onAppear { pickerItem = nil; loadError = nil }
        }
        .task(id: pickerItem) {
            guard let item = pickerItem else { return }
            image = nil
            loadError = nil
            let data = try? await item.loadTransferable(type: Data.self)
            guard !Task.isCancelled else { return }
            image = data.flatMap { UIImage(data: $0) }
            loadError = image == nil ? "Couldn’t read this photo. Choose another or take a new one." : nil
        }
        .onAppear {
            guard !initialized else { return }
            initialized = true
            at = app.logTime
            meal = MealType.suggested(for: at)
        }
        .task {
            // Straight to the camera (one tap fewer). The short wait lets the sheet finish presenting:
            // a cover presented mid-transition is dropped.
            guard !autoOpened, image == nil, UIImagePickerController.isSourceTypeAvailable(.camera) else { return }
            autoOpened = true
            try? await Task.sleep(nanoseconds: 500_000_000)
            if !Task.isCancelled, image == nil, pickerItem == nil { showCamera = true }
        }
    }
}

/// UIImagePickerController camera wrapper.
struct CameraPicker: UIViewControllerRepresentable {
    @Binding var image: UIImage?
    @Environment(\.dismiss) var dismiss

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
            parent.image = info[.originalImage] as? UIImage
            parent.dismiss()
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.dismiss() }
    }
}

/// Review or edit one entry. Any change marks it `edited` (Oliver's values win over the AI's).
struct EntryEditView: View {
    @ObservedObject var app = ExtrasApp.shared
    @Environment(\.dismiss) var dismiss
    @State var entry: FoodEntry
    @State private var retrying = false
    @State private var saveError: String?
    @State private var original: FoodEntry?
    @State private var saveMealName = ""
    @State private var askMealName = false
    @State private var mealStatus = ""

    private var isDraft: Bool { entry.status != .logged }
    private var canSave: Bool { !entry.items.isEmpty && entry.items.allSatisfy(\.isValidPortion) }

    var body: some View {
        Form {
            if let img = app.photo(for: entry) {
                Section { Image(uiImage: img).resizable().scaledToFit().frame(maxHeight: 220).frame(maxWidth: .infinity) }
            }
            if isDraft && !entry.needsReview {
                Section {
                    Text(entry.error ?? "Waiting for an estimate.").foregroundStyle(StrandPalette.statusWarning)
                    if entry.photoId != nil && app.provider() != nil && entry.items.isEmpty {
                        Button(retrying ? "Estimating…" : "Retry estimate") {
                            retrying = true
                            Task {
                                await app.retry(entry)
                                reloadEntry()
                                retrying = false
                            }
                        }
                    }
                    Text("Add items below to log this meal manually.").font(StrandFont.caption)
                }
            }
            if !entry.items.isEmpty {
                Section(entry.needsReview ? "Estimate · awaiting confirmation" : "Total") {
                    NutrientSummary(n: entry.totals)
                    if let c = entry.confidence, entry.aiOriginal != nil {
                        Label("AI confidence · \(c.rawValue)", systemImage: c == .low ? "exclamationmark.triangle" : "sparkles")
                            .foregroundStyle(c == .low ? StrandPalette.statusWarning : StrandPalette.textSecondary)
                        if let note = entry.note { Text(note).font(StrandFont.caption) }
                        if isDraft && c == .low {
                            Text("Check the ingredients and portions carefully.").font(StrandFont.caption)
                        }
                    }
                }
            }
            Section {
                Picker("Meal", selection: $entry.meal) { ForEach(MealType.allCases) { Text($0.title).tag($0) } }
                DatePicker("Time", selection: $entry.at)
            }
            Section(entry.needsReview ? "Tap to adjust portions or nutrients" : "Items") {
                ForEach($entry.items) { $item in ItemEditor(item: $item) }
                    .onDelete { entry.items.remove(atOffsets: $0) }
                Button { entry.items.append(EntryItem(name: "", grams: nil, nutrients: .zero)) } label: {
                    Label("Add item", systemImage: "plus")
                }
            }
            Section {
                if !entry.items.isEmpty && !canSave {
                    Text("Check each name, weight and nutrient amount.").foregroundStyle(StrandPalette.statusWarning)
                }
                if let saveError { Text(saveError).foregroundStyle(StrandPalette.statusCritical) }
                if !isDraft {
                    Button("Save") { save() }.bold().disabled(!canSave)
                    Button("Save as a meal…") { askMealName = true }.disabled(!canSave)
                    if !mealStatus.isEmpty { Text(mealStatus).font(StrandFont.caption) }
                }
                Button(isDraft ? "Discard photo entry" : "Delete entry", role: .destructive) { app.delete(entry); dismiss() }
            }
        }
        .disabled(retrying)
        .navigationTitle(entry.needsReview ? "Check estimate" : "Entry")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button(isDraft ? "Later" : "Cancel") { dismiss() } }
            if isDraft {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Confirm and log") { save() }.disabled(!canSave || retrying)
                }
            }
        }
        .onAppear { if original == nil { original = entry } }
        .alert("Save as meal", isPresented: $askMealName) {
            TextField("Name", text: $saveMealName)
            Button("Save") {
                let name = saveMealName.isEmpty ? entry.title : saveMealName
                do { try app.store.save(SavedMeal(name: name, items: entry.items)); mealStatus = "Saved as the meal “\(name)”." }
                catch { mealStatus = "Couldn't save the meal: \(error.localizedDescription)" }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    func reloadEntry() {
        if let e = try? app.store.entry(id: entry.id) { entry = e; original = e }
    }

    func save() {
        guard canSave else { return }
        do {
            if isDraft {
                guard try app.store.confirmPhoto(entry) else {
                    saveError = "This entry changed. Close it and open the latest version."
                    return
                }
                app.reload()
            } else if let original, original != entry {
                if original.items != entry.items { entry.edited = true }
                try app.store.save(entry)
                app.reload()
            }
            dismiss()
        } catch {
            saveError = "Couldn’t save this entry. \(error.localizedDescription)"
        }
    }
}

struct ItemEditor: View {
    @Binding var item: EntryItem
    @State private var expanded = false
    @State private var showFoods = false
    @State private var lookupFailed = false

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            if let grams = item.grams, grams > 0 {
                Button("Look up nutrition for this portion") { showFoods = true }
                    .buttonStyle(.borderless)
                if lookupFailed {
                    Text("Check the weight or choose another food.").foregroundStyle(StrandPalette.statusWarning)
                }
                Button("Adjust portion (\(grams.gramsText))") {
                    scaleTarget = NumberInput.text(grams)
                    askScale = true
                }
                .buttonStyle(.borderless)
            } else {
                Button("Set weight…") { scaleTarget = ""; askScale = true }
            }
            NumberRow("kcal", value: $item.nutrients.kcal)
            NumberRow("Protein g", value: $item.nutrients.proteinG)
            NumberRow("Carbs g", value: $item.nutrients.carbsG)
            NumberRow("Fat g", value: $item.nutrients.fatG)
            NumberRow("Fibre g", value: $item.nutrients.fiberG)
            NumberRow("Caffeine mg", value: $item.nutrients.caffeineMg)
            NumberRow("Alcohol g", value: $item.nutrients.alcoholG)
        } label: {
            VStack(alignment: .leading) {
                TextField("Name", text: $item.name)
                Text([item.grams?.gramsText, item.nutrients.kcal.kcalText].compactMap { $0 }.joined(separator: " · "))
                    .font(StrandFont.caption).foregroundStyle(StrandPalette.textSecondary).monospacedDigit()
            }
        }
        .onAppear { if item.name.isEmpty { expanded = true } }
        .sheet(isPresented: $showFoods) {
            NavigationStack {
                FoodSearchView(query: item.name) { food in
                    if let matched = item.usingFood(food) {
                        item = matched
                        lookupFailed = false
                    } else {
                        lookupFailed = true
                    }
                }
            }
        }
        .alert("New weight (g)", isPresented: $askScale) {
            TextField("grams", text: $scaleTarget).keyboardType(.decimalPad)
            Button("Apply") { if let adjusted { item = adjusted } }
                .disabled(adjusted == nil)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(item.grams == nil ? "Set the weight for the amounts entered." : "Calories and all nutrients will scale together.")
        }
    }

    private var adjusted: EntryItem? {
        guard let grams = NumberInput.parse(scaleTarget), grams > 0, grams <= 10_000 else { return nil }
        if item.grams != nil { return item.portion(grams: grams) }
        var copy = item
        copy.grams = grams
        return copy
    }

    @State private var askScale = false
    @State private var scaleTarget = ""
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
            Text(n.kcal.kcalText).font(StrandFont.headline)
            Text("Protein \(n.proteinG.gramsText) · Carbs \(n.carbsG.gramsText) · Fat \(n.fatG.gramsText)")
                .font(StrandFont.caption)
            if n.caffeineMg > 0 || n.alcoholG > 0 {
                Text([n.caffeineMg > 0 ? "Caffeine \(Int(n.caffeineMg)) mg" : nil, n.alcoholG > 0 ? "Alcohol \(n.alcoholG.gramsText)" : nil]
                    .compactMap { $0 }.joined(separator: " · ")).font(StrandFont.caption)
            }
        }
    }
}
#endif
