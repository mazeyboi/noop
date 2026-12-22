// fork: the bridge between NOOP and our screens (EXTRAS_PATCHES.md). It reads NOOP's data and changes none of it.
// The screens themselves are in Packages/NOOPExtras/Sources/NOOPExtrasUI.
import NOOPExtrasUI
import StrandDesign
import SwiftUI
import WhoopStore

/// Our three tabs first. Classic NOOP is one tap away, and opens by itself for anything only it can show.
struct HomeRoot: View {
    let homeScreenQuickActionsEnabled: Bool
    @EnvironmentObject private var repo: Repository
    @EnvironmentObject private var router: NavRouter
    @EnvironmentObject private var quickActions: HomeScreenQuickActionSceneDelegate
    @AppStorage(UnitPrefs.effortScaleKey) private var effortScaleRaw = EffortScale.hundred.rawValue
    @State private var classic = false

    var body: some View {
        Group {
            if classic {
                // Stacked, not an inset: NOOP's Today draws under a top inset and would lose its title.
                VStack(spacing: 0) {
                    backBar
                    RootTabView(homeScreenQuickActionsEnabled: homeScreenQuickActionsEnabled)
                }
            } else {
                HomeView(days: days, openClassic: { classic = true }, strapStatus: { StrapStatusRow() }, strapAlert: { StrapAlertRow() }) { screen in
                    switch screen {
                    case .devices: DevicesView()
                    case .workouts: WorkoutsView()
                    case .sleep: SleepView()
                    case .live: LiveView()
                    }
                }
                    .task {
                        // What RootTabView does at launch, since it is not on screen.
                        await repo.refresh()
                        let repo = repo
                        Task.detached(priority: .utility) {
                            await FolderBackup.catchUpIfDue(checkpoint: { await repo.checkpointForBackup() })
                        }
                    }
            }
        }
        // A quick action from the Home Screen icon waits in the queue; RootTabView takes it when it appears.
        .onChange(of: quickActions.pendingAction, initial: true) { _, action in
            if action != nil { classic = true }
        }
        .onChange(of: router.requestedDestination, initial: true) { _, destination in
            guard !classic, let destination else { return }
            classic = true
            // RootTabView only reacts to a change, so ask again once it is there.
            router.requestedDestination = nil
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(300))
                router.requestedDestination = destination
            }
        }
    }

    private var backBar: some View {
        HStack {
            Button { classic = false } label: {
                Label("Back to log", systemImage: "chevron.left").font(.body.weight(.medium))
                    .frame(minHeight: 44).contentShape(Rectangle())
            }
            .tint(StrandPalette.accent)
            .accessibilityIdentifier("back-to-log")
            Spacer()
        }
        .padding(.horizontal, 16)
        .background(StrandPalette.surfaceBase)
    }

    /// The last 90 days, oldest first. Today's row is the one NOOP itself shows as today (its day rolls over at 04:00).
    private var days: [BodyDay] {
        let scale = UnitPrefs.resolveEffortScale(effortScaleRaw)
        func body(_ d: DailyMetric, as day: String) -> BodyDay {
            var b = BodyDay(day: day, recovery: d.recovery, sleepMinutes: d.totalSleepMin,
                    effort: d.strain.map { UnitFormatter.effortValue($0, scale: scale) },
                    hrv: d.avgHrv, restingHR: d.restingHr.map(Double.init))
            b.deep = d.deepMin; b.rem = d.remMin; b.light = d.lightMin
            b.breathing = d.respRateBpm; b.steps = d.steps; b.activeKcal = d.activeKcalEst
            return b
        }
        let key = Repository.localDayKey(Date())
        var rows = repo.days.suffix(90).filter { $0.day < key }.map { body($0, as: $0.day) }
        if let today = repo.today, today.day == key { rows.append(body(today, as: key)) }
        return rows
    }
}

/// Only there when the strap needs something: charging soon, or a day without data. The numbers on Today depend on it.
private struct StrapAlertRow: View {
    @EnvironmentObject private var live: LiveState

    var body: some View {
        if let text {
            Label(text, systemImage: "exclamationmark.circle").font(.subheadline)
        }
    }

    private var text: String? {
        if live.connected, live.charging != true, let battery = live.batteryPct, battery <= 20 {
            return "Strap battery \(Int(battery.rounded()))%. Charge it soon."
        }
        if let at = live.lastSyncedAt, Date().timeIntervalSince1970 - at > 86_400 {
            return "Strap last synced \(Date(timeIntervalSince1970: at).formatted(.relative(presentation: .named)))."
        }
        return nil
    }
}

/// One line about the strap. Its own view, so a heartbeat redraws this line and nothing else.
private struct StrapStatusRow: View {
    @EnvironmentObject private var live: LiveState

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(live.connected ? "Connected" : "Not connected")
            if let detail { Text(detail).font(.subheadline).foregroundStyle(.secondary).monospacedDigit() }
        }
    }

    private var detail: String? {
        var parts: [String] = []
        if live.connected, let battery = live.batteryPct { parts.append("Battery \(Int(battery.rounded()))%") }
        if let at = live.lastSyncedAt {
            parts.append("Synced " + Date(timeIntervalSince1970: at).formatted(.relative(presentation: .named)))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " \u{00B7} ")
    }
}
