#if os(iOS)
import NOOPExtras
import SwiftUI

/// The day at a glance, and everything you can log. The log bar sits where the thumb is.
struct TodayPage<StrapAlert: View>: View {
    @EnvironmentObject private var model: ExtrasApp
    let days: [BodyDay]
    let strapAlert: () -> StrapAlert
    let showStrap: () -> Void
    let showBody: () -> Void
    @State private var medicine = MedicineState()
    @State private var food = FoodState()
    @State private var logging: Logging?

    /// Which small sheet is open. An `old` entry means it is being changed.
    private enum Logging: Identifiable {
        case weight(DisplayHealthEntry?), symptom(HealthType), note(DisplayHealthEntry?)
        var id: String {
            switch self {
            case .weight(let e): "weight-\(e?.id ?? "")"
            case .symptom(let t): "symptom-\(t.rawValue)"
            case .note(let e): "note-\(e?.id ?? "")"
            }
        }
    }

    var body: some View {
        let plan = model.plan
        List {
            Section {
                if model.isShowingToday { strapAlert().contentShape(Rectangle()).onTapGesture(perform: showStrap).accessibilityAddTraits(.isButton) }
                BodyStrip(day: days.last { $0.day == dayKey(model.selection.day) }, open: showBody)
                BudgetRow(plan: plan) { food.checkIn = true }
            }
            .listRowBackground(Color.surface)
            MedicineSection(kind: .medicine, state: $medicine)
            MedicineSection(kind: .supplement, state: $medicine)
            MealsSection(plan: plan, state: $food)
            loggedSection
            Section {} footer: { SyncFooter() }
        }
        .listSectionSpacing(.compact)
        .logList()
        .navigationTitle(dayName(model.selection.day))
        .toolbar { dayButtons }
        .safeAreaInset(edge: .bottom, spacing: 0) { logBar }
        .onAppear { model.rollDay() }
        .tint(.primary)                    // rows are text, not links; what is tappable by colour says so itself
        .refreshable { await model.sync(force: true) }
        .modifier(MedicineDialogs(state: $medicine))
        .modifier(FoodSheets(state: $food))
        .sheet(item: $logging) { what in
            switch what {
            case .weight(let old): WeightSheet(old: old)
            case .symptom(let type): SymptomSheet(type: type)
            case .note(let old): NoteSheet(old: old)
            }
        }
    }

    // MARK: day

    @ToolbarContentBuilder private var dayButtons: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            if !model.isShowingToday {
                Button("Today") { model.shiftDay(by: 3650) }.accessibilityIdentifier("day-today")
            }
            Button { model.shiftDay(by: -1) } label: { Image(systemName: "chevron.left") }
                .accessibilityLabel("Previous day").accessibilityIdentifier("day-back")
            Button { model.shiftDay(by: 1) } label: { Image(systemName: "chevron.right") }
                .disabled(model.isShowingToday)
                .accessibilityLabel("Next day").accessibilityIdentifier("day-forward")
        }
    }

    // MARK: log bar

    private var logBar: some View {
        HStack(spacing: 8) {
            Button { food.adding = true } label: {
                Label("Food", systemImage: "plus").font(.headline).labelStyle(.titleAndIcon)
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .foregroundStyle(Color.onAccent)
                    .background(Color.logAccent, in: .rect(cornerRadius: 14))
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Log food").accessibilityIdentifier("log-food")
            small("Weight", "scalemass", id: "log-weight") { logging = .weight(nil) }
            small("Symptom", "brain.head.profile", id: "log-symptom") { logging = .symptom(.migraine) }
            small("Note", "square.and.pencil", id: "log-note") { logging = .note(nil) }
        }
        .buttonStyle(.plain)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(.bar)
    }

    private func small(_ title: LocalizedStringKey, _ icon: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon).font(.body).frame(height: 20).accessibilityHidden(true)
                Text(title).font(.caption2).lineLimit(1).minimumScaleFactor(0.7)
            }
            .frame(width: 66).frame(minHeight: 50)
            .background(Color.surface, in: .rect(cornerRadius: 14))
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier(id)
    }

    // MARK: weight, symptoms, notes

    @ViewBuilder private var loggedSection: some View {
        let entries = (model.shownDay?.entries ?? []).filter { $0.value.type != .dose }
        if !entries.isEmpty {
            Section(header: Text("Also logged").textCase(nil)) {
                ForEach(entries) { e in loggedRow(e) }
            }
            .listRowBackground(Color.surface)
        }
    }

    @ViewBuilder private func loggedRow(_ e: DisplayHealthEntry) -> some View {
        let v = e.value
        if e.conflict {
            VStack(alignment: .leading, spacing: 4) {
                Text(title(v))
                HealthReviewButton(id: e.id)
            }
        } else {
            Button { change(e) } label: {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Image(systemName: icon(v.type)).foregroundStyle(.secondary).frame(width: 24).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title(v)).foregroundStyle(.primary).lineLimit(4)
                        if let detail = detail(v) { Text(detail).font(.subheadline).foregroundStyle(.secondary) }
                        if e.corrected { CorrectedMark() }
                    }
                    Spacer(minLength: 8)
                    if v.type == .weight || v.type == .note {
                        Text(clock(v.at)).font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                .frame(minHeight: 32).contentShape(Rectangle())
            }
            .swipeActions { Button("Delete", role: .destructive) { model.remove(e) } }
            .accessibilityIdentifier("logged-\(v.type.rawValue)")
        }
    }

    private func change(_ e: DisplayHealthEntry) {
        switch e.value.type {
        case .weight: logging = .weight(e)
        case .note: logging = .note(e)
        case .migraine, .illness: logging = .symptom(e.value.type)
        case .dose: break
        }
    }

    private func icon(_ type: HealthType) -> String {
        switch type {
        case .weight: "scalemass"
        case .note: "square.and.pencil"
        case .migraine: "brain.head.profile"
        case .illness: "thermometer.medium"
        case .dose: "pills"
        }
    }

    private func title(_ v: HealthData) -> String {
        let severity = v.severity.map { " \($0)/10" } ?? ""
        return switch v.type {
        case .weight: v.kg.map { "\(kiloText($0)) kg" } ?? "Weight"
        case .note: v.text ?? "Note"
        case .migraine: "Migraine" + severity
        case .illness: "Sick" + severity
        case .dose: v.name ?? "Dose"
        }
    }

    /// The default label is not worth repeating under the title.
    private func detail(_ v: HealthData) -> String? {
        guard v.type == .migraine || v.type == .illness, let t = v.text, !t.isEmpty,
              !["Migraine", "Ill", "Sick"].contains(t) else { return nil }
        return t
    }
}

/// YYYY-MM-DD of a local day, NOOP's own key.
func dayKey(_ date: Date) -> String {
    let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
}

/// Recovery, sleep and effort for the day. Measured, so there is nothing to log: a tap opens Body.
struct BodyStrip: View {
    let day: BodyDay?
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            Measures {
                Measure(label: "Recovery", value: day?.recovery.map { "\(Int($0.rounded()))" }, unit: "%")
                Measure(label: "Sleep", value: day?.sleepMinutes.map(sleepText))
                Measure(label: "Effort", value: day?.effort.map(effortText))
            }
            .padding(.vertical, 4).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens Body")
        .accessibilityIdentifier("body-strip")
    }
}

func sleepText(_ minutes: Double) -> String { "\(Int(minutes.rounded()) / 60)h \(String(format: "%02d", Int(minutes.rounded()) % 60))m" }
/// NOOP shows one decimal on the 0-21 scale and none on 0-100; a whole number needs none.
func effortText(_ v: Double) -> String { v.formatted(.number.precision(.fractionLength(0...1))) }

/// What is left to eat, then protein, carbs and fat. Over the target is a number, never a warning.
struct BudgetRow: View {
    @EnvironmentObject private var model: ExtrasApp
    let plan: DayPlan
    let openCheckIn: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if plan.hasTargets, let left = plan.kcal.remaining {
                    Text(wholeNumber(abs(left))).font(.largeTitle.weight(.semibold)).monospacedDigit()
                    Text(left < 0 ? "kcal over" : "kcal left").foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Text("\(wholeNumber(plan.kcal.eaten)) eaten").font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                } else {
                    Text(wholeNumber(plan.kcal.eaten)).font(.largeTitle.weight(.semibold)).monospacedDigit()
                    Text("kcal eaten").foregroundStyle(.secondary)
                }
            }
            .lineLimit(1).minimumScaleFactor(0.7)
            .accessibilityElement(children: .combine)
            if plan.hasTargets { ProgressView(value: plan.kcal.fraction).tint(.logAccent).accessibilityHidden(true) }
            Measures {
                macro("Protein", plan.protein)
                macro("Carbs", plan.carbs)
                macro("Fat", plan.fat)
            }
            if !plan.hasTargets {
                NavigationLink { TargetsForm() } label: { Text("Set targets").foregroundStyle(Color.logAccent) }.font(.subheadline)
            } else if model.isShowingToday, let c = model.newCheckin {
                // After Soma's weekly check-in, until it has been opened.
                Button(action: openCheckIn) {
                    HStack {
                        Text(c.kcalBefore.map { Int($0) == Int(c.kcal) } ?? false ? "Weekly check-in: target unchanged"
                             : "Weekly check-in: new target \(wholeNumber(c.kcal)) kcal")
                            .multilineTextAlignment(.leading)
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).accessibilityHidden(true)
                    }
                    .font(.subheadline).foregroundStyle(Color.logAccent)
                    .frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .padding(.bottom, -10)   // the 44 pt button already leaves this much air under its text
                .accessibilityIdentifier("new-targets")
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("day-header")
    }

    private func macro(_ name: LocalizedStringKey, _ p: TargetProgress) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(p.target.map { "\(Int(p.eaten.rounded())) / \(Int($0.rounded())) g" } ?? "\(Int(p.eaten.rounded())) g").monospacedDigit()
            Text(name).foregroundStyle(.secondary)
        }
        .font(.subheadline).lineLimit(1).minimumScaleFactor(0.7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
#endif
