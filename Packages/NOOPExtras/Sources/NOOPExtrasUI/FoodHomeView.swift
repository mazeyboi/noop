#if os(iOS)
import NOOPExtras
import StrandDesign
import SwiftUI

enum FoodSheet: Identifiable {
    case scan, search, quickAdd, drinks, savedMeals, settings, health
    case edit(FoodEntry)
    var id: String {
        switch self {
        case .scan: return "scan"
        case .search: return "search"
        case .quickAdd: return "quick"
        case .drinks: return "drinks"
        case .savedMeals: return "saved"
        case .settings: return "settings"
        case .health: return "health"
        case .edit(let e): return "edit-\(e.id)"
        }
    }

    @ViewBuilder var screen: some View {
        switch self {
        case .scan: BarcodeLogView()
        case .search: FoodSearchView()
        case .quickAdd: QuickAddView()
        case .drinks: DrinksView()
        case .savedMeals: SavedMealsView()
        case .settings: ExtrasSettingsView()
        case .health: HealthLogView()
        case .edit(let e): EntryEditView(entry: e)
        }
    }
}

/// "Log food" in NOOP's quick actions: straight to the camera.
public struct QuickFoodLog: View {
    public init() {}
    public var body: some View {
        NavigationStack { PhotoLogView() }
            .tint(StrandPalette.accent)
            .onDisappear { ExtrasApp.shared.reload() }
    }
}

/// One of NOOP's rings, drawn by the app. Only the big ones move.
public struct FoodGauge {
    public let value: Double
    public let goal: Double
    public let tint: Color
    public let animated: Bool
    public var fill: Double { goal > 0 ? value / goal : 0 }
}

/// The Food screen, put together like NOOP's Today: day and round buttons on top, rings, then headings with rows.
/// The app puts it in its own page frame and hands over its rings, which live in the app target
/// (StrandiOS/App/FoodLogScreen.swift).
public struct FoodLogContent<Gauge: View>: View {
    @ObservedObject private var app = ExtrasApp.shared
    @State private var sheet: FoodSheet?
    @State private var showPhoto = false
    @State private var showCalendar = false
    @AppStorage(CardAppearancePrefs.opacityKey) private var opacityPercent = CardAppearancePrefs.defaultPercent
    private let gauge: (FoodGauge) -> Gauge

    public init(@ViewBuilder gauge: @escaping (FoodGauge) -> Gauge) { self.gauge = gauge }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let error = app.startupError {
                LogCard { Text(error).font(StrandFont.body).foregroundStyle(StrandPalette.statusCritical) }
            } else {
                header.padding(.bottom, 8)
                rings
                photoRow
                notices
                waiting
                meals
                health
            }
        }
        .sheet(item: $sheet, onDismiss: { app.reload() }) { s in
            NavigationStack { s.screen }.tint(StrandPalette.accent)
        }
        .fullScreenCover(isPresented: $showPhoto, onDismiss: { app.reload() }) {
            NavigationStack { PhotoLogView() }.tint(StrandPalette.accent)
        }
        .onAppear {
            app.refreshDay()
            app.reload()
        }
        .task { await app.estimatePending() }
    }

    // MARK: day and buttons

    private var header: some View {
        HStack(spacing: 10) {
            Button { showCalendar = true } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Food").font(StrandFont.rounded(28)).foregroundStyle(StrandPalette.textPrimary)
                    HStack(spacing: 4) {
                        Text(dayLine)
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).accessibilityHidden(true)
                    }
                    .font(StrandFont.caption).foregroundStyle(StrandPalette.textSecondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Food, \(dayLine). Tap to pick a day.")
            .popover(isPresented: $showCalendar) {
                DatePicker("", selection: Binding(get: { app.day }, set: { app.pick($0); showCalendar = false }),
                           in: ...Date(), displayedComponents: [.date])
                    .datePickerStyle(.graphical).labelsHidden().padding(12)
                    .frame(minWidth: 320, minHeight: 360)
                    .presentationCompactAdaptation(.popover)
            }
            Spacer(minLength: 0)
            round(Button { sheet = .settings } label: { symbol("gearshape") }.accessibilityLabel("Food settings"))
            round(addMenu)
        }
    }

    private var dayLine: String {
        let calendar = Calendar.current
        let date = app.day.formatted(.dateTime.weekday(.wide).day().month(.wide))
        if calendar.isDateInToday(app.day) { return "Today, \(date)" }
        return calendar.isDateInYesterday(app.day) ? "Yesterday, \(date)" : date
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 15, weight: .bold)).foregroundStyle(StrandPalette.textPrimary)
            .frame(width: NoopMetrics.compactControlSize, height: NoopMetrics.compactControlSize)
    }

    /// The round glass of Today's header buttons, with the same stand-in before iOS 26.
    private func round(_ button: some View) -> some View {
        button.nativeLiquidGlassButtonChrome {
            button.buttonStyle(LogPressStyle())
                .background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().strokeBorder(.white.opacity(0.16), lineWidth: 0.8))
        }
    }

    private var addMenu: some View {
        Menu {
            Button("Search for a food", systemImage: "magnifyingglass") { sheet = .search }
            Button("Drink", systemImage: "cup.and.saucer") { sheet = .drinks }
            Button("Scan a barcode", systemImage: "barcode.viewfinder") { sheet = .scan }
            Button("Saved meals", systemImage: "star") { sheet = .savedMeals }
            Button("Just calories", systemImage: "number") { sheet = .quickAdd }
            Menu("Copy from the day before") { copyButtons(daysAgo: 1) }
            Menu("Copy from a week ago") { copyButtons(daysAgo: 7) }
        } label: {
            symbol("plus")
        }
        .menuStyle(.button)
        .accessibilityLabel("Add food")
    }

    private func copyButtons(daysAgo: Int) -> some View {
        ForEach(MealType.allCases) { meal in
            Button(meal.title) { app.copyMeal(meal, fromDaysAgo: daysAgo) }
        }
    }

    // MARK: the day so far

    private var eaten: Nutrients { app.totals.logged }
    private var cardOpacity: Double { max(0, min(1, Double(opacityPercent) / 100)) }

    private var rings: some View {
        VStack(spacing: 12) {
            HStack(alignment: .top, spacing: 4) {
                ring("Calories", eaten.kcal, app.targets?.kcal, "kcal", StrandPalette.metricAmber)
                ring("Protein", eaten.proteinG, app.targets?.proteinG, "g", StrandPalette.metricCyan)
                ring("Carbs", eaten.carbsG, app.targets?.carbsG, "g", StrandPalette.chargeColor)
                ring("Fat", eaten.fatG, app.targets?.fatG, "g", StrandPalette.metricRose)
            }
            if eaten.caffeineMg > 0 || eaten.alcoholG > 0 {
                Text([eaten.caffeineMg > 0 ? "Caffeine \(Int(eaten.caffeineMg)) mg" : nil,
                      eaten.alcoholG > 0 ? "Alcohol \(eaten.alcoholG.gramsText)" : nil]
                    .compactMap { $0 }.joined(separator: " · "))
                    .font(StrandFont.caption).foregroundStyle(StrandPalette.textTertiary)
            }
        }
        .padding(.vertical, NoopMetrics.space4)
        .padding(.horizontal, NoopMetrics.space3)
        .frame(maxWidth: .infinity)
        .background(NoopPanelSurface(cornerRadius: 26, elevated: true, surfaceOpacity: cardOpacity))
    }

    private func ring(_ name: String, _ value: Double, _ goal: Double?, _ unit: String, _ tint: Color) -> some View {
        let goal = goal ?? 0
        return VStack(spacing: 5) {
            ZStack {
                gauge(FoodGauge(value: value, goal: goal, tint: tint, animated: true))
                CountUpText(value: value, format: { String(Int($0.rounded())) },
                            font: StrandFont.rounded(value >= 999.5 ? 16 : 20), color: StrandPalette.textPrimary)
                    .allowsHitTesting(false)
            }
            .frame(width: 72, height: 72)
            Text(name).font(StrandFont.overline).tracking(1.0).textCase(.uppercase)
                .foregroundStyle(StrandPalette.textSecondary).lineLimit(1).minimumScaleFactor(0.7)
            Text(goal > 0 ? "of \(Int(goal)) \(unit)" : unit)
                .font(StrandFont.caption).foregroundStyle(StrandPalette.textTertiary).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue(goal > 0 ? "\(Int(value.rounded())) of \(Int(goal)) \(unit)" : "\(Int(value.rounded())) \(unit)")
    }

    /// The way in. Same quiet row as "Start session" under the rings on Today.
    private var photoRow: some View {
        Button { showPhoto = true } label: {
            HStack(spacing: 10) {
                Image(systemName: "camera.fill").font(.system(size: 14, weight: .semibold)).foregroundStyle(StrandPalette.accent)
                Text("Photo of your meal").font(StrandFont.subhead).foregroundStyle(StrandPalette.textPrimary)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(StrandPalette.textTertiary)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 48)
            .background(NoopPanelSurface(cornerRadius: 18, surfaceOpacity: cardOpacity))
            .contentShape(Rectangle())
        }
        .buttonStyle(LogPressStyle())
        .accessibilityLabel("Photo of your meal")
    }

    @ViewBuilder private var notices: some View {
        if let banner = app.banner {
            notice(banner, button: "OK") { app.banner = nil }
        }
        if app.undoable != nil {
            notice("Entry deleted.", button: "Undo") { app.undoDelete() }
        }
        if app.entries.contains(where: { $0.status != .logged && !$0.needsReview && $0.items.isEmpty }), app.provider() == nil {
            notice("Your photos are saved. Sign in with ChatGPT to have them read.", button: "Set up") { sheet = .settings }
        }
        if let problem = app.syncProblem {
            notice(problem, button: "Try again") { Task { await app.sync(force: true) } }
        }
    }

    private func notice(_ text: String, button: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        HStack {
            Text(text).font(StrandFont.caption).foregroundStyle(StrandPalette.textSecondary)
            Spacer(minLength: 8)
            Button(button, action: action).font(StrandFont.subhead).foregroundStyle(StrandPalette.accent).frame(minHeight: 44)
        }
        .padding(.horizontal, 14)
        .background(NoopPanelSurface(cornerRadius: 18, surfaceOpacity: cardOpacity))
    }

    // MARK: the list

    @ViewBuilder private var waiting: some View {
        let drafts = app.entries.filter { $0.status != .logged }
        if !drafts.isEmpty {
            VStack(spacing: 8) {
                head("Check and log")
                rows(drafts)
            }
        }
    }

    @ViewBuilder private var meals: some View {
        let done = app.entries.filter { $0.status == .logged }
        if done.isEmpty {
            VStack(spacing: 8) {
                head("Meals")
                Text("Nothing logged yet").font(StrandFont.caption).foregroundStyle(StrandPalette.textTertiary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(14)
                    .background(NoopPanelSurface(cornerRadius: 20, surfaceOpacity: cardOpacity))
            }
        }
        ForEach(MealType.allCases) { meal in
            let items = done.filter { $0.meal == meal }
            if !items.isEmpty {
                VStack(spacing: 8) {
                    head(LocalizedStringKey(meal.title), items.reduce(0) { $0 + $1.shownTotals.kcal }.kcalText)
                    rows(items)
                }
            }
        }
    }

    private var health: some View {
        VStack(spacing: 8) {
            head("Health log")
            let planned = app.plannedDoses
            LogRow(title: "Medicine & notes",
                   detail: planned.total > 0 ? "\(planned.done) of \(planned.total) doses logged" : "Medicine, weight, symptoms",
                   tint: StrandPalette.accent) {
                gauge(FoodGauge(value: Double(planned.done), goal: Double(planned.total), tint: StrandPalette.accent,
                                animated: false))
            } action: { sheet = .health }
        }
    }

    private func head(_ title: LocalizedStringKey, _ trailing: String? = nil) -> some View {
        LogHead(title, trailing: trailing).padding(.horizontal, 2).padding(.top, 4)
    }

    private func rows(_ entries: [FoodEntry]) -> some View {
        ForEach(entries) { e in
            LogRow(title: e.title, detail: e.detail, detailColor: e.detailColor,
                   value: e.status == .logged || e.needsReview ? e.shownTotals.kcal.kcalText : "",
                   tint: StrandPalette.metricAmber) {
                if let photo = e.photoId {
                    PhotoThumb(photoId: photo)
                } else {   // how much of the day's calories this was
                    gauge(FoodGauge(value: e.shownTotals.kcal, goal: app.targets?.kcal ?? 0, tint: StrandPalette.metricAmber,
                                    animated: false))
                }
            } action: { sheet = .edit(e) }
                .contextMenu {
                    Button("Delete", systemImage: "trash", role: .destructive) { app.delete(e) }
                }
        }
    }
}

private extension FoodEntry {
    var detail: String {
        switch status {
        case .pending:
            if needsReview { return confidence == .low ? "Unsure. Please check it" : "Tap to check and log" }
            return error ?? "Waiting to be read"
        case .failed: return error ?? "Couldn't read the photo. Tap to try again."
        case .logged: return at.formatted(date: .omitted, time: .shortened)
        }
    }

    var detailColor: Color {
        switch status {
        case .logged: return StrandPalette.textTertiary
        case .pending: return needsReview ? StrandPalette.statusWarning : StrandPalette.textTertiary
        case .failed: return StrandPalette.statusCritical
        }
    }
}

struct SyncStatusRow: View {
    @ObservedObject var app = ExtrasApp.shared
    var body: some View {
        HStack {
            if app.syncing { ProgressView().controlSize(.small) }
            Text(text).font(StrandFont.footnote).foregroundStyle(StrandPalette.textTertiary)
            Spacer()
            Button("Sync now") { Task { await app.sync(force: true) } }
                .font(StrandFont.footnote).foregroundStyle(StrandPalette.accent).disabled(app.syncing)
        }
    }
    var text: String {
        if app.syncing { return "Syncing…" }
        let last = app.lastSyncSuccess.map { "Last synced \($0.formatted(.relative(presentation: .named)))." }
        guard let r = app.lastSync else { return last ?? "Syncs to Soma on your home Wi-Fi." }
        if let e = r.error { return [e.message, last].compactMap { $0 }.joined(separator: " ") }
        if let e = r.healthError { return "Health log not synced. " + e.message }
        let n = r.sent.values.reduce(0, +) + r.healthSent
        return "Synced \(n) record\(n == 1 ? "" : "s")\(r.photos > 0 ? ", \(r.photos) photos" : "")"
            + (r.quarantined > 0 ? ", \(r.quarantined) rejected (see settings)" : "")
    }
}
#endif
