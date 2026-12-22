#if os(iOS)
import NOOPExtras
import SwiftUI

/// What the medicine rows are asking about. Kept by the page, because a sheet attached to a Section never opens.
struct MedicineState {
    var asking: DoseRow?
    var askingPRN: HealthProduct?
    var retiming: DisplayHealthEntry?
    var webReview: WebDoseReview?
    var retimingFromReview: DisplayHealthEntry?
    var syncReview: String?
}

extension ExtrasApp {
    func taken(_ p: HealthProduct) -> [DisplayHealthEntry] {
        (shownDay?.entries ?? []).filter { $0.value.productID == p.id && $0.value.status == .taken }
    }
}

extension ProductKind {
    var title: String { self == .medicine ? "Medicine" : "Supplements" }
}

/// Medicine, or supplements, in the order of the day, then what is taken as needed. One tap marks a dose taken;
/// tap again to change or undo it, swipe to skip it.
struct MedicineSection: View {
    @EnvironmentObject private var model: ExtrasApp
    let kind: ProductKind
    @Binding var state: MedicineState

    var body: some View {
        if let day = model.shownDay {
            let planned = day.doses(kind).filter { $0.product?.asNeeded != true }
                .enumerated().sorted { a, b in
                    let x = minutes(a.element), y = minutes(b.element)
                    return x == y ? a.offset < b.offset : x < y
                }.map(\.element)
            let asNeeded = day.products.filter { $0.asNeeded && $0.kind == kind }
            let extra = day.webDoses.filter { dose in
                guard dose.kind == kind else { return false }
                guard let product = day.products.first(where: { $0.id == dose.productID }),
                      let slot = dose.slot, product.plannedSlots.contains(slot) else { return true }
                if case .web = day.doseState(productID: product.id, slot: slot) { return false }
                return true
            }
            if !planned.isEmpty || !asNeeded.isEmpty || !extra.isEmpty {
                Section {
                    ForEach(planned) { row in doseRow(row) }
                    ForEach(asNeeded) { p in asNeededRow(p, day) }
                    ForEach(extra) { dose in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(dose.name)
                            Text("Logged in Soma \u{00B7} \(webSummary(dose))").foregroundStyle(.secondary).font(.subheadline)
                        }
                        .accessibilityElement(children: .combine)
                    }
                } header: {
                    HStack {
                        let count = day.planned(kind)
                        Text(kind.title)
                        Spacer()
                        if count.total > 0 { Text("\(count.done) of \(count.total)").monospacedDigit() }
                    }
                    .textCase(nil)
                }
                .listRowBackground(Color.surface)
            } else if kind == .medicine, day.products.isEmpty, !model.hasToken {
                Section(header: Text("Medicine and supplements").textCase(nil)) {
                    Button { model.wantsSettings = true } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Connect to Soma").foregroundStyle(Color.logAccent)
                            Text("Your lists come from there.").font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("medicine-connect")
                }
                .listRowBackground(Color.surface)
            }
        }
    }

    private func minutes(_ row: DoseRow) -> Int { row.slot.map { ReminderSettings.usualMinutes($0) } ?? .max }

    private func doseRow(_ row: DoseRow) -> some View {
        let dose = row.product.flatMap { model.shownDay?.doseState(productID: $0.id, slot: row.slot) }
        let web: WebDose?
        if case .web(let value) = dose { web = value } else { web = nil }
        let review: Bool
        if case .review = dose { review = true } else { review = false }
        let status = web == nil ? row.entry?.value.status : .taken
        let amount = web?.amount ?? row.entry?.value.amount ?? row.product?.amount
        return Button {
            if let p = row.product, review || web != nil {
                openReview(p, slot: row.slot, phone: row, canLog: review && row.entry == nil)
            } else if let entry = row.entry, entry.conflict {
                state.syncReview = entry.id
            } else if row.entry != nil {
                state.asking = row
            } else if let p = row.product {
                model.logDose(p, slot: row.slot)
            }
        } label: {
            HStack {
                Image(systemName: review ? "exclamationmark.circle" : status == .taken ? "checkmark.circle.fill" : status == .skipped ? "minus.circle" : "circle")
                    .font(.title2)
                    .foregroundStyle(review ? Color.primary : status == .taken ? Color.logAccent : .secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading) {
                    Text(row.product?.name ?? row.entry?.value.name ?? "")
                        .foregroundStyle(.primary)
                    Text([amount, row.slot?.slotTitle].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", "))
                        .font(.subheadline).foregroundStyle(.secondary)
                    if review {
                        Text("Review Soma dose").font(.subheadline).foregroundStyle(.secondary)
                    } else if let web {
                        Text("Logged in Soma · \(clock(web.at))").font(.subheadline).foregroundStyle(.secondary)
                    } else if row.entry?.conflict == true {
                        Text("Review sync issue").font(.subheadline).foregroundStyle(.secondary)
                    } else if row.entry?.corrected == true {
                        CorrectedMark()
                    }
                }
                Spacer()
                if let entry = row.entry {
                    Text(status == .skipped ? "Skipped" : clock(entry.value.at))
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
        }
        .swipeActions {
            if row.entry == nil, !review, web == nil, let p = row.product {
                Button("Skipped") { model.logDose(p, slot: row.slot, status: .skipped) }.tint(.gray)
            }
        }
        .contextMenu {
            if row.entry == nil, !review, web == nil, let p = row.product {
                Button("Taken") { model.logDose(p, slot: row.slot) }
                Button("Skipped") { model.logDose(p, slot: row.slot, status: .skipped) }
            }
        }
        .accessibilityValue(review ? "Review Soma dose" : web != nil ? "Taken, logged in Soma" :
                            status == .taken ? "Taken" : status == .skipped ? "Skipped" : "Open")
        .accessibilityIdentifier("dose-\(row.product?.name ?? "")-\(row.slot ?? "")")
    }

    private func asNeededRow(_ p: HealthProduct, _ day: HealthDay) -> some View {
        let doses = model.taken(p)
        let needsReview = !day.webDoseReview(productID: p.id, slot: nil).isEmpty
        // the first dose of the day is one tap; after that a stray tap must not add one
        return Button {
            if needsReview {
                let last = day.doses(p.kind).last { $0.entry?.id == doses.last?.id && $0.entry != nil }
                openReview(p, slot: nil, phone: last, canLog: true)
            }
            else if doses.isEmpty { model.logDose(p, slot: nil) }
            else { state.askingPRN = p }
        } label: {
            HStack {
                Image(systemName: "plus.circle").font(.title2).foregroundStyle(Color.logAccent)
                VStack(alignment: .leading) {
                    Text(p.name).foregroundStyle(.primary)
                    Text(p.amount).font(.subheadline).foregroundStyle(.secondary)
                    if needsReview { Text("Review Soma dose").font(.subheadline).foregroundStyle(.secondary) }
                }
                Spacer()
                if let last = doses.last {
                    Text("\(doses.count)x, last \(last.value.at.formatted(date: .omitted, time: .shortened))")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
        }
        .swipeActions { if let last = doses.last { Button("Delete", role: .destructive) { model.remove(last) } } }
        .accessibilityIdentifier("prn-\(p.name)")
    }

    private func openReview(_ product: HealthProduct, slot: String?, phone: DoseRow?, canLog: Bool) {
        let doses = model.shownDay?.webDoseReview(productID: product.id, slot: slot) ?? []
        guard !doses.isEmpty else { return }
        let knownSlot = slot != nil && doses.contains { $0.slot == slot }
        state.webReview = WebDoseReview(product: product, slot: slot, doses: doses,
                                  phone: phone?.entry == nil ? nil : phone, canLog: canLog && !knownSlot)
    }

    private func webSummary(_ dose: WebDose) -> String {
        let amount = dose.amount
        return amount.isEmpty ? "At \(clock(dose.at))" : "\(amount) at \(clock(dose.at))"
    }
}

/// The questions and sheets behind the medicine rows.
struct MedicineDialogs: ViewModifier {
    @EnvironmentObject private var model: ExtrasApp
    @Binding var state: MedicineState

    func body(content: Content) -> some View {
        content
        .confirmationDialog(state.asking.map(title) ?? "", isPresented: Binding(get: { state.asking != nil }, set: { if !$0 { state.asking = nil } }),
                            titleVisibility: .visible, presenting: state.asking) { row in
            if let entry = row.entry {
                Button("Change time") { state.retiming = entry }
                Button("Delete", role: .destructive) { model.remove(entry) }
            }
        }
        .confirmationDialog(state.askingPRN.map(prnTitle) ?? "", isPresented: Binding(get: { state.askingPRN != nil }, set: { if !$0 { state.askingPRN = nil } }),
                            titleVisibility: .visible, presenting: state.askingPRN) { p in
            Button(model.isShowingToday ? "Log another dose now" : "Log another dose") { model.logDose(p, slot: nil) }
            if let last = model.taken(p).last {
                Button("Change time of the last") { state.retiming = last }
                Button("Delete the last", role: .destructive) { model.remove(last) }
            }
        }
        .sheet(item: $state.retiming) { entry in
            TimePicker(entry: entry) { model.setTime(entry, to: $0); state.retiming = nil }
                .presentationDetents([.large])
        }
        .sheet(item: $state.webReview) { review in
            NavigationStack {
                List {
                    Section {
                        ForEach(review.doses) { dose in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(dose.name)
                                Text(webSummary(dose)).foregroundStyle(.secondary)
                            }
                        }
                    } header: {
                        Text("Already logged in Soma")
                            .textCase(nil)
                    }
                    .listRowBackground(Color.surface)
                    if let phone = review.phone, let entry = phone.entry {
                        Section(header: Text("This iPhone").textCase(nil)) {
                            Text(title(phone))
                            if let amount = entry.value.amount, !amount.isEmpty {
                                Text(amount).foregroundStyle(.secondary)
                            }
                            if entry.conflict {
                                HealthReviewButton(id: entry.id)
                            } else {
                                Button("Change iPhone dose time") { state.retimingFromReview = entry }
                                Button("Undo iPhone dose", role: .destructive) {
                                    model.remove(entry)
                                    state.webReview = nil
                                }
                            }
                        }
                        .listRowBackground(Color.surface)
                    }
                    if review.canLog {
                        Section {
                            Button("Log another dose anyway") {
                                model.logDose(review.product, slot: review.slot, confirmedWebDoses: review.doses)
                                state.webReview = nil
                            }
                            .foregroundStyle(.secondary)
                        } footer: {
                            Text("Only if you took two.")
                        }
                        .listRowBackground(Color.surface)
                    }
                }
                .logList()
                .navigationTitle(review.slot.map { "\(review.product.name) · \($0.slotTitle)" } ?? review.product.name)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { state.webReview = nil } } }
                .sheet(item: $state.retimingFromReview) { entry in
                    TimePicker(entry: entry) { model.setTime(entry, to: $0); state.retimingFromReview = nil; state.webReview = nil }
                }
            }
        }
        .sheet(isPresented: Binding(get: { state.syncReview != nil }, set: { if !$0 { state.syncReview = nil } })) {
            HealthReviewSheet(entryID: state.syncReview)
        }
    }

    private func title(_ row: DoseRow) -> String {
        guard let e = row.entry else { return row.product?.name ?? "" }
        let what = e.value.status == .skipped ? "skipped" : "taken \(e.value.at.formatted(date: .omitted, time: .shortened))"
        return "\(row.product?.name ?? e.value.name ?? ""), \(what)"
    }

    private func prnTitle(_ p: HealthProduct) -> String {
        let doses = model.taken(p)
        guard let last = doses.last else { return p.name }
        return "\(p.name), \(doses.count)x\(model.isShowingToday ? " today" : ""), last \(last.value.at.formatted(date: .omitted, time: .shortened))"
    }


    private func webSummary(_ dose: WebDose) -> String {
        let amount = dose.amount
        return amount.isEmpty ? "At \(clock(dose.at))" : "\(amount) at \(clock(dose.at))"
    }
}

struct WebDoseReview: Identifiable {
    let product: HealthProduct
    let slot: String?
    let doses: [WebDose]
    let phone: DoseRow?
    let canLog: Bool
    var id: String { "\(product.id)-\(slot ?? "")" }
}

/// Moves a logged dose to when it was really taken (today or earlier, never later than now).
struct TimePicker: View {
    let entry: DisplayHealthEntry
    let done: (Date) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var at = Date()

    var body: some View {
        NavigationStack {
            DatePicker("Taken at", selection: $at, in: ...Date(), displayedComponents: [.date, .hourAndMinute])
                .datePickerStyle(.graphical)
                .padding()
                .navigationTitle(entry.value.name ?? "When")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) { Button("Save") { done(at) } }
                }
                .onAppear { at = entry.value.at }
        }
        .presentationDetents([.medium, .large])
    }
}
#endif
