#if os(iOS)
import NOOPExtras
import StrandDesign
import SwiftUI

struct HealthLogView: View {
    @ObservedObject private var app = ExtrasApp.shared
    @State private var day: HealthDay?
    @State private var readError: String?
    @State private var editing: HealthEntry?

    var body: some View {
        List {
            Section {
                HStack {
                    Button { app.shiftDay(-1) } label: { Image(systemName: "chevron.left") }
                        .accessibilityLabel("Previous day")
                    Spacer()
                    Text(app.day.formatted(.dateTime.weekday().day().month().year())).font(StrandFont.headline)
                    Spacer()
                    Button { app.shiftDay(1) } label: { Image(systemName: "chevron.right") }
                        .accessibilityLabel("Next day")
                        .disabled(Calendar.current.isDateInToday(app.day))
                }
                .buttonStyle(.borderless)
            }
            if let day {
                Section {
                    if day.pending > 0 {
                        Text("\(day.pending) unsent changes on this phone").foregroundStyle(StrandPalette.statusWarning)
                    }
                    if let review = day.reviewDate {
                        Button("Review conflict from \(review.formatted(date: .abbreviated, time: .omitted))") {
                            let days = Calendar.current.dateComponents([.day], from: app.day,
                                                                       to: Calendar.current.startOfDay(for: review)).day
                            app.shiftDay(days ?? 0)
                        }
                    }
                    if let error = app.lastSync?.healthError ?? app.lastSync?.error {
                        if error == .http(409) {
                            Text("A version in Soma differs from this phone. Review the conflict before syncing that entry.")
                                .foregroundStyle(StrandPalette.statusWarning)
                        } else {
                            Text("Waiting for updates from Soma. \(error.message)").foregroundStyle(StrandPalette.statusWarning)
                        }
                    }
                    HStack {
                        if let date = day.refreshedAt {
                            Text("Last checked \(date.formatted(date: .abbreviated, time: .shortened))")
                        } else {
                            Text("Sync to get your medicine and supplement list from Soma.")
                        }
                        Spacer()
                        if app.syncing { ProgressView() }
                        else { Button("Sync now") { Task { await app.sync(force: true) } } }
                    }
                }
                .font(StrandFont.subhead)
                Text("Phone entries only. Check Soma for doses recorded directly there.")
                    .font(StrandFont.caption)
                doseSection(.medicine, day)
                doseSection(.supplement, day)
                Section("Weight, notes and symptoms") {
                    Button { editing = HealthEntry(type: .weight, at: app.logTime) } label: {
                        Label("Log weight", systemImage: "scalemass")
                    }
                    Menu {
                        Button("Note") { editing = HealthEntry(type: .note, at: app.logTime) }
                        Button("Illness") { editing = HealthEntry(type: .illness, at: app.logTime) }
                        Button("Migraine") { editing = HealthEntry(type: .migraine, at: app.logTime) }
                    } label: {
                        Label("Add note or symptom", systemImage: "square.and.pencil")
                    }
                    ForEach(day.entries.filter { $0.value.type != .dose }) { entry in
                        Button { editing = entry.source } label: {
                            VStack(alignment: .leading) {
                                Text(entry.value.type.rawValue.capitalized).font(StrandFont.headline)
                                if !entry.conflict {
                                    if let kg = entry.value.kg { Text("\(kg.formatted()) kg") }
                                    if let text = entry.value.text { Text(text) }
                                    if let severity = entry.value.severity { Text("Severity \(severity)/10") }
                                    Text(entry.value.at, style: .time).font(StrandFont.caption)
                                }
                                correction(entry)
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(entry.conflict && entry.rejectedVersion == nil)
                    }
                }
            } else if let readError {
                Text(readError).foregroundStyle(StrandPalette.statusCritical)
            }
        }
        .navigationTitle("Health log")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { app.refreshDay(); reload() }
        .onChange(of: app.day) { _, _ in reload() }
        .onChange(of: app.syncing) { _, syncing in if !syncing { reload() } }
        .refreshable { await app.sync(force: true) }
        .sheet(item: $editing, onDismiss: reload) { entry in
            NavigationStack {
                HealthEditor(entry: entry, displayed: day?.entries.first { $0.id == entry.id })
            }
        }
    }

    private func reload() {
        do {
            day = try app.store.healthDay(on: app.day)
            readError = nil
        } catch {
            day = nil
            readError = "Couldn’t load the health log. \(error.localizedDescription)"
        }
    }

    @ViewBuilder private func correction(_ entry: DisplayHealthEntry) -> some View {
        if entry.rejectedVersion != nil {
            Text("Conflict · tap to review").foregroundStyle(StrandPalette.statusWarning)
        } else if entry.conflict {
            Text("Conflict · review in Soma").foregroundStyle(StrandPalette.statusWarning)
        } else if entry.corrected {
            Text("Corrected in Soma").font(StrandFont.caption).foregroundStyle(StrandPalette.textSecondary)
        }
    }

    private func doseSection(_ kind: ProductKind, _ day: HealthDay) -> some View {
        let products = day.products.filter { $0.kind == kind }
        let showPlan = Calendar.current.isDateInToday(app.day)
        let rows = day.doses(kind).filter { showPlan || $0.entry != nil }
        return Section {
            ForEach(rows) { row in
                Button {
                    if let entry = row.entry {
                        editing = entry.source
                    } else if let product = row.product {
                        editing = HealthEntry(product: product, slot: row.slot, at: app.logTime, status: .taken)
                    }
                } label: {
                    doseLabel(row)
                }
                .buttonStyle(.plain)
                .disabled(row.entry?.conflict == true && row.entry?.rejectedVersion == nil)
            }
            if !products.isEmpty {
                Menu {
                    ForEach(products) { product in
                        Button(product.name) {
                            editing = HealthEntry(product: product, slot: nil, at: app.logTime, status: .taken)
                        }
                    }
                } label: {
                    Label("As needed or extra dose", systemImage: "plus.circle")
                }
            } else if rows.isEmpty {
                Text(showPlan ? "No products in the saved list" : "No phone entries").foregroundStyle(StrandPalette.textSecondary)
            }
        } header: {
            Text(kind == .medicine ? "Medicine" : "Supplements")
        }
    }

    private func doseLabel(_ row: DoseRow) -> some View {
        let value = row.entry?.value
        return VStack(alignment: .leading) {
            HStack(alignment: .firstTextBaseline) {
                Text(value?.name ?? row.product?.name ?? "").font(StrandFont.headline)
                Spacer()
                if let entry = row.entry {
                    if !entry.conflict {
                        Text("\(entry.value.status == .taken ? "Taken" : "Skipped") · \(entry.value.at.formatted(date: .omitted, time: .shortened))")
                    }
                } else {
                    Text("Not logged on phone").foregroundStyle(StrandPalette.textSecondary)
                }
            }
            Text([row.slot ?? (row.product?.asNeeded == true ? "As needed" : "Extra dose"),
                  value?.amount ?? row.product?.amount ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                .font(StrandFont.subhead).foregroundStyle(StrandPalette.textSecondary)
            if let note = value?.note { Text(note) }
            if let entry = row.entry { correction(entry) }
        }
        .contentShape(Rectangle())
    }
}

private struct HealthEditor: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var app = ExtrasApp.shared
    let original: HealthEntry
    let corrected: Bool
    @State private var rejectedVersion: Int?
    @State private var confirmingReplacement = false
    @State private var draft: HealthEntry
    @State private var weight: String
    @State private var problem: String?
    @State private var deleting = false

    init(entry: HealthEntry, displayed: DisplayHealthEntry?) {
        original = entry
        corrected = displayed?.corrected == true
        _rejectedVersion = State(initialValue: displayed?.rejectedVersion)
        var initial = entry
        if entry.data.type == .illness || entry.data.type == .migraine {
            initial.data.severity = entry.data.severity ?? 1
        }
        _draft = State(initialValue: initial)
        _weight = State(initialValue: entry.data.kg.map { String($0) } ?? "")
    }

    var body: some View {
        Form {
            if rejectedVersion != nil {
                Text("Compare this phone’s entry with Soma before replacing the server version. Cancel keeps both versions for review.")
                    .foregroundStyle(StrandPalette.statusWarning)
                if original.deleted { Text("This phone marked the entry for deletion.") }
            }
            if corrected {
                Text("Editing the original phone entry. Fields corrected in Soma keep their displayed values until you undo the correction there.")
                    .foregroundStyle(StrandPalette.statusWarning)
            }
            Section {
                DatePicker("When", selection: $draft.data.at, in: ...Date())
                switch draft.data.type {
                case .dose:
                    Picker("Status", selection: $draft.data.status) {
                        Text("Taken").tag(Optional(DoseStatus.taken))
                        Text("Skipped").tag(Optional(DoseStatus.skipped))
                    }
                    .pickerStyle(.segmented)
                    TextField("Amount and unit", text: Binding(get: { draft.data.amount ?? "" },
                                                              set: { draft.data.amount = $0 }))
                    TextField("Note (optional)", text: Binding(get: { draft.data.note ?? "" },
                                                              set: { draft.data.note = $0.isEmpty ? nil : $0 }), axis: .vertical)
                case .weight:
                    TextField("Weight in kg", text: $weight)
                        .keyboardType(.decimalPad)
                        .onChange(of: weight) { _, text in draft.data.kg = NumberInput.parse(text) }
                    Text("20–300 kg").font(StrandFont.caption)
                case .note, .illness, .migraine:
                    TextField("What happened?", text: Binding(get: { draft.data.text ?? "" },
                                                              set: { draft.data.text = $0 }), axis: .vertical)
                    if let severity = draft.data.severity {
                        Stepper("Severity \(severity)/10", value: Binding(get: { draft.data.severity ?? 1 },
                                                                       set: { draft.data.severity = $0 }), in: 1...10)
                    }
                }
            }
            if original.data.version > 0 {
                Button(original.data.status == .skipped ? "Undo skip" : "Delete entry", role: .destructive) {
                    deleting = true
                }
                .confirmationDialog("Remove this entry?", isPresented: $deleting, titleVisibility: .visible) {
                    Button("Remove", role: .destructive) { save(deleted: true) }
                }
            }
            if let problem { Text(problem).foregroundStyle(StrandPalette.statusCritical) }
        }
        .navigationTitle(draft.data.name ?? draft.data.type.rawValue.capitalized)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    if rejectedVersion != nil { confirmingReplacement = true }
                    else { save() }
                }
                .disabled(!draft.data.valid || draft.data.at > Date())
                .confirmationDialog("Replace the server version with this phone entry?",
                                    isPresented: $confirmingReplacement, titleVisibility: .visible) {
                    Button("Replace on next sync", role: .destructive) { save() }
                }
            }
        }
    }

    private func save(deleted: Bool = false) {
        do {
            try app.store.saveHealth(deleted ? original : draft, deleted: deleted, replacingVersion: rejectedVersion)
            dismiss()
        } catch {
            problem = error.localizedDescription
        }
    }
}
#endif
