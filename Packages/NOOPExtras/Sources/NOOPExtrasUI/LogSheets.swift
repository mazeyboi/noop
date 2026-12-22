#if os(iOS)
import NOOPExtras
import SwiftUI

/// The frame around every small log sheet: Cancel, a title, Save.
private struct LogSheet<Content: View>: View {
    @Environment(\.dismiss) private var dismiss
    let title: LocalizedStringKey
    let canSave: Bool
    /// The keyboard covers most of a half sheet, so sheets that open with it are full height.
    var typing = false
    /// True when it was saved.
    let save: () -> Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        NavigationStack {
            Form(content: content)
                .logList()
                .contentMargins(.top, 12, for: .scrollContent)
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") {
                            guard save() else { return }
                            UINotificationFeedbackGenerator().notificationOccurred(.success)
                            dismiss()
                        }
                        .disabled(!canSave).accessibilityIdentifier("log-save")
                    }
                }
        }
        .tint(.logAccent)
        .presentationDetents(typing ? [.large] : [.medium, .large])
    }
}

/// Deleting what is being changed.
private struct DeleteRow: View {
    @EnvironmentObject private var model: ExtrasApp
    @Environment(\.dismiss) private var dismiss
    let entry: DisplayHealthEntry

    var body: some View {
        Section { Button("Delete", role: .destructive) { model.remove(entry); dismiss() } }
            .listRowBackground(Color.surface)
    }
}

struct WeightSheet: View {
    @EnvironmentObject private var model: ExtrasApp
    let old: DisplayHealthEntry?
    @State private var text = ""
    @State private var at = Date()
    @FocusState private var focused: Bool

    private var kg: Double? { parseNumber(text).flatMap { (20...300).contains($0) ? $0 : nil } }

    var body: some View {
        LogSheet(title: "Weight", canSave: kg != nil, typing: true, save: { kg.map { model.logWeight($0, at: at, replacing: old) } ?? false }) {
            Section {
                HStack(alignment: .firstTextBaseline) {
                    TextField(model.weights.last.map { kiloText($0.kg) } ?? "0", text: $text)
                        .font(.largeTitle.weight(.semibold)).monospacedDigit()
                        .keyboardType(.decimalPad).focused($focused).replacesOnTyping()
                        .accessibilityLabel("Weight in kilograms").accessibilityIdentifier("weight-kg")
                    Text("kg").foregroundStyle(.secondary)
                }
                DatePicker("When", selection: $at, in: ...Date())
            }
            .listRowBackground(Color.surface)
            if let old { DeleteRow(entry: old) }
        }
        .onAppear {
            at = old?.value.at ?? model.logTime
            text = old?.value.kg.map { $0.formatted(.number.grouping(.never)) } ?? ""
            focused = true
        }
    }
}

struct NoteSheet: View {
    @EnvironmentObject private var model: ExtrasApp
    let old: DisplayHealthEntry?
    @State private var text = ""
    @State private var at = Date()
    @FocusState private var focused: Bool

    var body: some View {
        LogSheet(title: "Note", canSave: !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, typing: true,
                 save: { model.logNote(text, at: at, replacing: old) }) {
            Section {
                TextField("What happened?", text: $text, axis: .vertical).lineLimit(3...10).focused($focused)
                    .accessibilityIdentifier("note-text")
                DatePicker("When", selection: $at, in: ...Date())
            }
            .listRowBackground(Color.surface)
            if let old { DeleteRow(entry: old) }
        }
        .onAppear {
            at = old?.value.at ?? model.logTime
            text = old?.value.text ?? ""
            focused = true
        }
    }
}

/// Migraine or sick, 1 to 10, once per day. Big targets: it is often used in the dark with a headache.
struct SymptomSheet: View {
    @EnvironmentObject private var model: ExtrasApp
    @State var type: HealthType
    @State private var severity: Int?
    @State private var text = ""

    private var current: DisplayHealthEntry? { model.shownDay?.entries.first { $0.value.type == type } }

    /// As-needed medicine already taken that day, so the migraine and its pill read together.
    private var doses: [DisplayHealthEntry] {
        guard type == .migraine, let day = model.shownDay else { return [] }
        let asNeeded = Set(day.products.filter { $0.asNeeded && $0.kind == .medicine }.map(\.id))
        return day.entries.filter { $0.value.status == .taken && $0.value.productID.map(asNeeded.contains) == true }
    }

    var body: some View {
        LogSheet(title: "Symptom", canSave: severity != nil, save: {
            model.setSymptom(type, severity: severity, text: text)
            return true
        }) {
            Section {
                Picker("Symptom", selection: $type) {
                    Text("Migraine").tag(HealthType.migraine)
                    Text("Sick").tag(HealthType.illness)
                }
                .pickerStyle(.segmented)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 5), spacing: 8) {
                    ForEach(1...10, id: \.self) { n in
                        Button { severity = n } label: {
                            Text("\(n)").font(.title3.weight(n == severity ? .semibold : .regular)).monospacedDigit()
                                .frame(maxWidth: .infinity, minHeight: 48)
                                .foregroundStyle(n == severity ? Color.onAccent : .primary)
                                .background(n == severity ? Color.logAccent : Color(.tertiarySystemFill), in: .rect(cornerRadius: 10))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Severity \(n) of 10")
                        .accessibilityAddTraits(n == severity ? .isSelected : [])
                        .accessibilityIdentifier("severity-\(n)")
                    }
                }
                .padding(.vertical, 4)
                TextField("Note (optional)", text: $text)
            } footer: { Text("1 is barely there, 10 is the worst.") }
            .listRowBackground(Color.surface)
            if !doses.isEmpty {
                Section(header: Text("Taken that day").textCase(nil)) {
                    ForEach(doses) { d in LabeledContent(d.value.name ?? "Medicine", value: clock(d.value.at)) }
                }
                .listRowBackground(Color.surface)
            }
            if let current { DeleteRow(entry: current) }
        }
        .onAppear(perform: load)
        .onChange(of: type) { load() }
    }

    private func load() {
        severity = current?.value.severity
        let old = current?.value.text ?? ""
        text = ["Migraine", "Ill"].contains(old) ? "" : old
    }
}
#endif
