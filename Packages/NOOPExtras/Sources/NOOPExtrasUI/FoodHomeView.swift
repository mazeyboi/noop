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

/// Everything below the title of the Food screen. The app puts it in its own page frame and hands over its own
/// liquid gauge (StrandiOS/App/FoodLogScreen.swift); both live in the app target.
public struct FoodLogContent<Gauge: View>: View {
    @ObservedObject private var app = ExtrasApp.shared
    @State private var sheet: FoodSheet?
    @State private var showPhoto = false
    @State private var fill: Double = 0
    private let gauge: (Double) -> Gauge

    public init(@ViewBuilder gauge: @escaping (Double) -> Gauge) { self.gauge = gauge }

    public var body: some View {
        VStack(alignment: .leading, spacing: NoopMetrics.sectionGap) {
            if let error = app.startupError {
                LogCard { Text(error).font(StrandFont.body).foregroundStyle(StrandPalette.statusCritical) }
            } else {
                LogDayBar()
                hero
                actions
                notices
                waiting
                logged
                LogCard(padding: 12) {
                    LogLink(title: "Medicine, weight & notes", icon: "heart.text.square") { sheet = .health }
                    Divider().opacity(0.4)
                    LogLink(title: "Food settings", icon: "gearshape") { sheet = .settings }
                }
                SyncStatusRow()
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
            withAnimation(.easeOut(duration: 0.9)) { fill = fraction }
        }
        .onChange(of: fraction) { _, now in withAnimation(.easeOut(duration: 0.9)) { fill = now } }
        .task { await app.estimatePending() }
    }

    // MARK: the day so far

    private var eaten: Nutrients { app.totals.logged }
    private var goal: Double { app.targets?.kcal ?? 0 }
    private var fraction: Double { goal > 0 ? min(1, eaten.kcal / goal) : 0 }

    private var hero: some View {
        LogCard {
            VStack(spacing: NoopMetrics.cardInnerSpacing) {
                ZStack {
                    gauge(fill).frame(width: 184, height: 184)
                    VStack(spacing: 2) {
                        CountUpText(value: eaten.kcal, format: { String(Int($0.rounded())) },
                                    font: StrandFont.rounded(40, weight: .bold), color: StrandPalette.textPrimary)
                            .shadow(color: .black.opacity(0.5), radius: 6, y: 1)
                        Text(goal > 0 ? "of \(Int(goal)) kcal" : "kcal")
                            .font(StrandFont.subhead).foregroundStyle(StrandPalette.textSecondary)
                    }
                    .allowsHitTesting(false)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Calories eaten")
                .accessibilityValue(goal > 0 ? "\(Int(eaten.kcal)) of \(Int(goal))" : "\(Int(eaten.kcal))")
                if goal > 0 {
                    let left = goal - eaten.kcal
                    Text(left >= 0 ? "\(Int(left.rounded())) kcal left" : "\(Int((-left).rounded())) kcal over")
                        .font(StrandFont.footnote).foregroundStyle(StrandPalette.textTertiary)
                }
                HStack(spacing: 14) {
                    macro("Protein", eaten.proteinG, app.targets?.proteinG)
                    macro("Carbs", eaten.carbsG, app.targets?.carbsG)
                    macro("Fat", eaten.fatG, app.targets?.fatG)
                }
                if eaten.caffeineMg > 0 || eaten.alcoholG > 0 {
                    Text([eaten.caffeineMg > 0 ? "Caffeine \(Int(eaten.caffeineMg)) mg" : nil,
                          eaten.alcoholG > 0 ? "Alcohol \(eaten.alcoholG.gramsText)" : nil]
                        .compactMap { $0 }.joined(separator: " · "))
                        .font(StrandFont.footnote).foregroundStyle(StrandPalette.textTertiary)
                }
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func macro(_ name: LocalizedStringKey, _ grams: Double, _ target: Double?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name).font(StrandFont.footnote).foregroundStyle(StrandPalette.textSecondary)
            Text("\(Int(grams.rounded())) g").font(StrandFont.headline).foregroundStyle(StrandPalette.textPrimary).monospacedDigit()
            if let target, target > 0 {
                ProgressView(value: min(max(grams, 0), target), total: target).tint(StrandPalette.accent)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    // MARK: logging

    private var actions: some View {
        VStack(spacing: NoopMetrics.gap) {
            NoopButton("Photo of your meal", systemImage: "camera.fill", kind: .primary, fullWidth: true) { showPhoto = true }
            HStack(spacing: NoopMetrics.gap) {
                NoopButton("Find", systemImage: "magnifyingglass", kind: .secondary, fullWidth: true) { sheet = .search }
                NoopButton("Drink", systemImage: "cup.and.saucer.fill", kind: .secondary, fullWidth: true) { sheet = .drinks }
                Menu {
                    Button("Scan a barcode", systemImage: "barcode.viewfinder") { sheet = .scan }
                    Button("Saved meals", systemImage: "star") { sheet = .savedMeals }
                    Button("Just calories", systemImage: "plus") { sheet = .quickAdd }
                    Menu("Copy from the day before") { copyButtons(daysAgo: 1) }
                    Menu("Copy from a week ago") { copyButtons(daysAgo: 7) }
                } label: {
                    Label("More", systemImage: "ellipsis")
                }
                .menuStyle(.button)
                .buttonStyle(NoopButtonStyle(.secondary, fullWidth: true))
            }
        }
    }

    private func copyButtons(daysAgo: Int) -> some View {
        ForEach(MealType.allCases) { meal in
            Button(meal.title) { app.copyMeal(meal, fromDaysAgo: daysAgo) }
        }
    }

    @ViewBuilder private var notices: some View {
        if let banner = app.banner {
            notice(Text(banner), button: "OK") { app.banner = nil }
        }
        if app.undoable != nil {
            notice(Text("Entry deleted."), button: "Undo") { app.undoDelete() }
        }
        if app.entries.contains(where: { $0.status != .logged && !$0.needsReview && $0.items.isEmpty }), app.provider() == nil {
            notice(Text("Your photos are saved. Sign in with ChatGPT to have them read."), button: "Set up") { sheet = .settings }
        }
    }

    private func notice(_ text: Text, button: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        LogCard {
            HStack {
                text.font(StrandFont.subhead).foregroundStyle(StrandPalette.textPrimary)
                Spacer(minLength: 8)
                Button(button, action: action).font(StrandFont.headline).foregroundStyle(StrandPalette.accent)
                    .frame(minHeight: 44)
            }
        }
    }

    // MARK: the list

    @ViewBuilder private var waiting: some View {
        let drafts = app.entries.filter { $0.status != .logged }
        if !drafts.isEmpty {
            LogCard(padding: 18) {
                Text("Check and log").strandOverline()
                rows(drafts)
            }
        }
    }

    private var logged: some View {
        let done = app.entries.filter { $0.status == .logged }
        return LogCard(padding: 18) {
            if done.isEmpty {
                Text("Nothing logged yet").font(StrandFont.subhead).foregroundStyle(StrandPalette.textTertiary)
            }
            ForEach(MealType.allCases) { meal in
                let items = done.filter { $0.meal == meal }
                if !items.isEmpty {
                    HStack {
                        Text(meal.title).strandOverline()
                        Spacer()
                        Text(items.reduce(0) { $0 + $1.totals.kcal }.kcalText)
                            .font(StrandFont.footnote).foregroundStyle(StrandPalette.textTertiary).monospacedDigit()
                    }
                    rows(items)
                }
            }
        }
    }

    private func rows(_ entries: [FoodEntry]) -> some View {
        VStack(spacing: 0) {
            ForEach(entries) { e in
                Button { sheet = .edit(e) } label: { EntryRow(entry: e) }
                    .buttonStyle(LogPressStyle())
                    .contextMenu {
                        Button("Delete", systemImage: "trash", role: .destructive) { app.delete(e) }
                    }
                    .padding(.vertical, 6)
                if e.id != entries.last?.id { Divider().opacity(0.4) }
            }
        }
    }
}

struct EntryRow: View {
    let entry: FoodEntry
    var body: some View {
        HStack(spacing: 12) {
            if let photo = entry.photoId {
                PhotoThumb(photoId: photo)
            } else {
                Image(systemName: icon).font(.system(size: 17, weight: .semibold)).foregroundStyle(StrandPalette.accent)
                    .frame(width: 44, height: 44)
                    .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(StrandPalette.surfaceInset))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title).font(StrandFont.body).foregroundStyle(StrandPalette.textPrimary).lineLimit(1)
                Text(subtitle).font(StrandFont.footnote).foregroundStyle(subtitleColor).lineLimit(2)
            }
            Spacer(minLength: 8)
            if entry.status == .logged || entry.needsReview {
                Text(entry.totals.kcal.kcalText).font(StrandFont.subhead.weight(.semibold))
                    .foregroundStyle(entry.status == .logged ? StrandPalette.textPrimary : StrandPalette.textTertiary).monospacedDigit()
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var icon: String {
        switch entry.method {
        case .photo_ai: return "camera"
        case .barcode: return "barcode"
        case .search: return "fork.knife"
        case .quick_add: return "plus"
        case .custom: return "square.and.pencil"
        }
    }

    private var subtitle: String {
        switch entry.status {
        case .pending:
            if entry.needsReview { return entry.confidence == .low ? "Unsure. Please check it" : "Tap to check and log" }
            return entry.error ?? "Waiting to be read"
        case .failed: return entry.error ?? "Couldn't read the photo. Tap to try again."
        case .logged: return entry.at.formatted(date: .omitted, time: .shortened)
        }
    }

    private var subtitleColor: Color {
        switch entry.status {
        case .logged: return StrandPalette.textSecondary
        case .pending: return entry.needsReview ? StrandPalette.statusWarning : StrandPalette.textSecondary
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
