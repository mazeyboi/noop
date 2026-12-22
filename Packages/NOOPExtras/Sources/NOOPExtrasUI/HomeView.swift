#if os(iOS)
import NOOPExtras
import SwiftUI

/// One day of strap data, handed over by the app: this package never touches NOOP's own types.
public struct BodyDay: Equatable, Identifiable, Sendable {
    public var id: String { day }
    /// YYYY-MM-DD, the local day.
    public let day: String
    public let recovery: Double?
    public let sleepMinutes: Double?
    /// On the scale chosen in NOOP (0-100 or 0-21).
    public let effort: Double?
    public let hrv: Double?
    public let restingHR: Double?
    /// Minutes of deep, REM and light sleep.
    public var deep: Double?, rem: Double?, light: Double?
    /// Breaths a minute, asleep.
    public var breathing: Double?
    public var steps: Int?
    public var activeKcal: Double?

    public init(day: String, recovery: Double?, sleepMinutes: Double?, effort: Double?, hrv: Double?, restingHR: Double?) {
        self.day = day; self.recovery = recovery; self.sleepMinutes = sleepMinutes
        self.effort = effort; self.hrv = hrv; self.restingHR = restingHR
    }
}

/// NOOP's own screens that open inside ours.
public enum NOOPScreen: Hashable, Sendable { case devices, workouts, sleep, live }

/// The app's first screen: Today, Body and Settings. The app supplies the strap data and NOOP's own screens.
public struct HomeView<StrapStatus: View, StrapAlert: View, Screen: View>: View {
    @ObservedObject private var model = ExtrasApp.shared
    @State private var page = Page.today
    private let days: [BodyDay]
    private let strapStatus: () -> StrapStatus
    private let strapAlert: () -> StrapAlert
    private let screen: (NOOPScreen) -> Screen
    private let openClassic: () -> Void

    enum Page: Hashable { case today, body, settings }

    /// - Parameters:
    ///   - days: oldest first.
    ///   - strapStatus: one line about the strap. It watches the strap itself, so a heartbeat redraws only that line.
    ///   - strapAlert: one line on Today when the strap needs something, otherwise nothing.
    public init(days: [BodyDay], openClassic: @escaping () -> Void, @ViewBuilder strapStatus: @escaping () -> StrapStatus,
                @ViewBuilder strapAlert: @escaping () -> StrapAlert, @ViewBuilder screen: @escaping (NOOPScreen) -> Screen) {
        self.days = days; self.openClassic = openClassic
        self.strapStatus = strapStatus; self.strapAlert = strapAlert; self.screen = screen
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "--page"), i + 1 < args.count {
            _page = State(initialValue: ["body": .body, "settings": .settings][args[i + 1]] ?? .today)
        }
        #endif
    }

    public var body: some View {
        if let error = model.startupError {
            ContentUnavailableView {
                Label("Can't open the log", systemImage: "exclamationmark.triangle")
            } description: { Text(error) } actions: {
                Button("Open classic NOOP", action: openClassic)
            }
        } else {
            TabView(selection: $page) {
                NavigationStack { TodayPage(days: days, strapAlert: strapAlert, showStrap: { page = .settings }, showBody: { page = .body }) }
                    .tabItem { Label("Today", systemImage: "checklist") }.tag(Page.today)
                NavigationStack { BodyPage(days: days, screen: screen, openClassic: openClassic) }
                    .tabItem { Label("Body", systemImage: "waveform.path.ecg") }.tag(Page.body)
                NavigationStack { SettingsPage(strapStatus: strapStatus, devices: { screen(.devices) }, openClassic: openClassic) }
                    .tabItem { Label("Settings", systemImage: "gearshape") }.tag(Page.settings)
            }
            .tint(.logAccent)
            .environmentObject(model)
            .onChange(of: model.wantsSettings) { _, wants in
                if wants { page = .settings; model.wantsSettings = false }
            }
            .alert("NOOP", isPresented: Binding(get: { model.banner != nil }, set: { if !$0 { model.banner = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(model.banner ?? "") }
        }
    }
}
#endif
