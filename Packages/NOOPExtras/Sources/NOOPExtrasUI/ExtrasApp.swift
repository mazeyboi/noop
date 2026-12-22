#if os(iOS)
import Foundation
import NOOPExtras
import SwiftUI
import ImageIO
import UIKit

/// The log's shared state: one local store, synced with Soma when the phone is home. Owned by the app for its whole life.
@MainActor
public final class ExtrasApp: ObservableObject {
    /// One model per process, so the app and the Shortcuts action share one database connection.
    public static let shared = ExtrasApp()

    /// Today, always (Shortcuts and reminders). The screens show `shownDay`.
    @Published private(set) var today: HealthDay?
    /// The day Food and Health show and log to. Follows today until an earlier day is picked.
    @Published private(set) var selection = DaySelection(now: Date())
    @Published private(set) var shownDay: HealthDay?
    @Published private(set) var lastSync: SyncReport?
    @Published private(set) var syncing = false
    @Published private(set) var healthReview: [HealthReviewEntry] = []
    @Published private(set) var rejectedSyncCount = 0
    @Published private(set) var refused: [RefusedHealth] = []
    @Published private(set) var syncStateUnavailable = false
    @Published private(set) var lastDelivery: Date?
    @Published var banner: String?
    /// Set by views that want the Settings tab; RootView switches and clears it.
    @Published var wantsSettings = false
    /// Bumped on every change, so screens that read other days reload.
    @Published private(set) var revision = 0
    @Published private(set) var food: [FoodEntry] = []
    /// Not counted yet and from an earlier day: kept in view until checked or deleted.
    @Published private(set) var earlierUnlogged: [FoodEntry] = []
    @Published private(set) var estimating = false
    @Published private(set) var targets: Targets?
    @Published private(set) var weights: [WeightPoint] = []
    @Published private(set) var intake: [IntakeDay] = []
    @Published private(set) var expenditure: Expenditure?
    /// Soma's coach (last copy, works offline). Nil when Soma has none: the phone's own targets then stand.
    @Published private(set) var coach: Coach?
    @Published private(set) var seenCheckin: String?

    let store: ExtrasStore?
    let photos: PhotoStore?
    let secrets: SecretStore
    let transport: HTTPTransport
    let chatGPT: ChatGPTAuth
    private var queue: EstimationQueue?
    let startupError: String?
    /// Made-up data in memory, for screenshots and UI tests (`--demo-food`, or `--demo-empty` for a first run). Never syncs.
    let demo: Bool

    private init() {
        let args = ProcessInfo.processInfo.arguments
        #if DEBUG
        demo = args.contains("--demo-food") || args.contains("--demo-empty")
        #else
        demo = false
        #endif
        let secrets: SecretStore = demo ? MemorySecretStore() : KeychainSecretStore()
        self.secrets = secrets
        let transport = URLSessionTransport.ephemeral()
        self.transport = transport
        let chatGPT = ChatGPTAuth(secrets: secrets, transport: transport)
        self.chatGPT = chatGPT
        var store: ExtrasStore?, photos: PhotoStore?, error: String?
        do {
            let s = try ExtrasStore(db: demo ? ExtrasDatabase.inMemory() : ExtrasDatabase.open(at: ExtrasDatabase.defaultURL()))
            let dir = demo ? FileManager.default.temporaryDirectory.appendingPathComponent("demo-photos") : try PhotoStore.defaultDirectory()
            photos = try PhotoStore(directory: dir, store: s)
            store = s
        } catch let e {
            error = "The log couldn't open its database: \(e.localizedDescription)"
        }
        self.store = store
        self.photos = photos
        self.startupError = error
        if let store, let photos {
            queue = EstimationQueue(store: store, photos: photos, provider: {
                ProviderFactory.make(settings: ProviderSettings.load(from: try? store.kv(ProviderSettings.kvKey)),
                                     secrets: secrets, transport: transport, chatGPT: chatGPT)
            })
            #if DEBUG
            if args.contains("--demo-food") {
                try? store.seedDemo()
                DemoFood.seed(store: store, photos: photos, unmatched: args.contains("--unmatched-food"))
            }
            #endif
        }
        reload()
    }

    /// Call once at launch, after NOOP has set its own notification handler: "Taken" on a reminder can start the app
    /// in the background, and then no screen is built.
    public func start() { reminders.start(self) }

    /// Called by the app when it comes to the foreground.
    public func appBecameActive() {
        // Never under an open sheet: what is being typed keeps the day it was started on.
        if !isPresenting { selection.refresh(now: Date()) }
        reload()
        // A return from Soma can bring new web doses even when the last sync was recent.
        Task { await sync(force: true) }
        Task { await estimatePending() }
    }

    private var isPresenting: Bool {
        UIApplication.shared.connectedScenes.contains {
            ($0 as? UIWindowScene)?.keyWindow?.rootViewController?.presentedViewController != nil
        }
    }

    /// A screen appeared: move on to the new day if it is following today.
    func rollDay() {
        let before = selection
        selection.refresh(now: Date())
        if selection != before { reload() }
    }

    func shiftDay(by days: Int) {
        selection.shift(by: days, now: Date())
        reload()
    }

    var isShowingToday: Bool { selection.isToday(now: Date()) }
    /// When something logged now belongs, on the day the screen shows.
    var logTime: Date { selection.logTime(now: Date()) }

    func reload() {
        today = try? store?.healthDay(on: Date())
        shownDay = try? store?.healthDay(on: selection.day)
        food = ((try? store?.entries(on: selection.day)) ?? []).filter { !$0.deleted }
        targets = try? store?.targets()
        weights = (try? store?.weights()) ?? []
        intake = (try? store?.intake()) ?? []
        expenditure = try? store?.expenditure()
        coach = try? store?.coach()
        seenCheckin = try? store?.seenCheckin()
        if let store {
            // Unknown state counts as "not synced", never as "all synced".
            do {
                hasLocalChanges = try store.hasUnsyncedChanges() || !store.photosToUpload().isEmpty
                healthReview = try store.healthReviewEntries()
                rejectedSyncCount = try store.quarantined().count
                refused = try store.refusedHealth()
                syncStateUnavailable = false
            } catch {
                hasLocalChanges = true
                syncStateUnavailable = true
            }
        }
        rescheduleReminders()
        let shown = selection.day
        earlierUnlogged = ((try? store?.unloggedEntries()) ?? []).filter { !Calendar.current.isDate($0.at, inSameDayAs: shown) }
        revision += 1
    }

    // MARK: food

    /// Soma's targets when it sends them (read-only here), else the ones typed on this phone.
    var somaTargets: Bool { coach?.targets != nil }
    var plan: DayPlan { DayPlan.make(entries: food, targets: coach?.targets?.asTargets ?? targets) }

    /// The latest check-in, until the owner has said "Got it".
    var newCheckin: Coach.CheckIn? {
        guard somaTargets, let c = coach?.lastCheckin, c.key != seenCheckin else { return nil }
        return c
    }

    func markCheckinSeen() {
        guard let c = coach?.lastCheckin else { return }
        try? store?.markCheckinSeen(c)
        reload()
    }

    /// Daily targets; kcal 0 clears them. A zero carbs or fat target means that one is not set.
    func setTargets(kcal: Double, proteinG: Double, carbsG: Double, fatG: Double) {
        do { try store?.save(Targets(kcal: kcal, proteinG: proteinG, carbsG: carbsG, fatG: fatG)) }
        catch { banner = "Couldn't save targets: \(error.localizedDescription)" }
        reload()
        Task { await sync(force: true) }
    }

    @discardableResult
    func quickAdd(name: String, kcal: Double, proteinG: Double?, carbsG: Double?, fatG: Double?, meal: MealType) -> Bool {
        guard let store, let entry = FoodEntry.quickAdd(name: name, kcal: kcal, proteinG: proteinG, carbsG: carbsG,
                                                         fatG: fatG, at: logTime, meal: meal) else { return false }
        return saveFood { try store.save(entry) }
    }

    /// A food from the table at `grams`.
    @discardableResult
    func add(_ food: Food, grams: Double, meal: MealType, method: EntryMethod = .search) -> Bool {
        let item = food.item(grams: grams)
        guard let store, item.isValidPortion else { return false }
        return saveFood { try store.save(FoodEntry.new(at: logTime, meal: meal, method: method, items: [item])) }
    }

    /// Foods typed in by hand for a barcode are kept, so the next scan finds them without the network.
    /// `offline` = the lookup itself failed (not "unknown product").
    func lookupBarcode(_ code: String) async -> (food: Food?, offline: Bool) {
        if let local = (try? store?.food(barcode: code)) ?? nil { return (local, false) }
        guard let products else { return (nil, false) }
        do { return (try await products.product(barcode: code), false) } catch { return (nil, true) }
    }

    /// Packaged products by name. Only when asked for: it sends the search text to Open Food Facts. nil = could not reach it.
    func searchProducts(_ query: String) async -> [Food]? {
        guard let products else { return nil }
        return try? await products.search(query)
    }

    private var products: OpenFoodFacts? {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        return store.map { OpenFoodFacts(transport: transport, store: $0, appVersion: version) }
    }

    func saveCustomFood(_ food: Food) -> Bool {
        guard let store else { return false }
        return saveFood { try store.save(food) }
    }

    /// One item, already scaled to the amount eaten.
    @discardableResult
    func add(_ item: EntryItem, meal: MealType, method: EntryMethod = .search) -> Bool {
        guard let store, item.isValidPortion else { return false }
        return saveFood { try store.save(FoodEntry.new(at: logTime, meal: meal, method: method, items: [item])) }
    }

    func recent(limit: Int = 30) -> [FoodEntry] { (try? store?.recentEntries(limit: limit)) ?? [] }

    @discardableResult
    func relog(_ entry: FoodEntry, meal: MealType) -> Bool {
        guard let store else { return false }
        return saveFood { try store.relog(entry, at: logTime, meal: meal) }
    }

    private func saveFood(_ write: () throws -> Void) -> Bool {
        do { try write() } catch {
            banner = "Couldn't save: \(error.localizedDescription)"
            return false
        }
        reload()
        Task { await sync(force: true) }
        return true
    }

    var canEstimate: Bool { provider() != nil }

    var providerSettings: ProviderSettings? {
        get { store.flatMap { ProviderSettings.load(from: try? $0.kv(ProviderSettings.kvKey)) } }
        set { try? store?.setKV(ProviderSettings.kvKey, newValue?.json); objectWillChange.send() }
    }

    func provider() -> FoodVisionProvider? {
        ProviderFactory.make(settings: providerSettings, secrets: secrets, transport: transport, chatGPT: chatGPT)
    }

    func estimatePending() async {
        guard let queue, !demo else { return }
        estimating = true
        await queue.runPending()
        estimating = false
        reload()
    }

    /// Saves the photo as a waiting entry first (nothing is lost offline), then reads it. Returns the entry to check.
    func logPhoto(_ image: UIImage, takenAt: Date? = nil, meal: MealType? = nil) async -> FoodEntry? {
        guard let store, let photos, let queue, let jpeg = ImageTools.downscaledJPEG(image) else {
            banner = "Couldn't read that photo."
            return nil
        }
        do {
            let at = min(takenAt ?? logTime, Date())
            var e = FoodEntry.new(at: at, meal: meal ?? MealType.suggested(for: at), method: .photo_ai, status: .pending)
            e.photoId = try photos.save(jpeg: jpeg)
            try store.save(e)
            reload()
            estimating = true
            _ = await queue.estimate(entryId: e.id)
            estimating = false
            reload()
            return try store.entry(id: e.id)
        } catch {
            banner = "Couldn't save the photo: \(error.localizedDescription)"
            return nil
        }
    }

    func photo(for entry: FoodEntry) -> UIImage? {
        entry.photoId.flatMap { photos?.data(id: $0) }.flatMap(UIImage.init(data:))
    }

    /// Approves a read photo, or saves changes to a logged meal. Returns why not, or nil.
    func confirm(_ entry: FoodEntry, original: FoodEntry) -> String? {
        guard let store else { return "The log isn't open." }
        do {
            if entry.status != .logged {
                guard entry.canConfirmTableDraft else { return "Match each food to the table or remove it before logging." }
                guard try store.confirmPhoto(entry, replacing: original) else {
                    return "This meal changed meanwhile. Close it and open it again."
                }
            } else {
                var e = entry
                if original.items != entry.items { e.edited = true }
                try store.save(e)
            }
        } catch { return "Couldn't save: \(error.localizedDescription)" }
        reload()
        Task { await sync(force: true) }
        return nil
    }

    func deleteFood(_ entry: FoodEntry) {
        do { try store?.deleteEntry(id: entry.id) } catch { banner = "Couldn't delete: \(error.localizedDescription)" }
        reload()
        Task { await sync(force: true) }
    }

    func retry(_ entry: FoodEntry) async {
        try? queue?.retry(entryId: entry.id)
        await estimatePending()
    }

    func signInWithChatGPT() async -> String? {
        guard !demo else { return nil }
        switch await ChatGPTLogin(auth: chatGPT).signIn() {
        case .signedIn:
            providerSettings = .chatGPT
            Task { await estimatePending() }
            return nil
        case .cancelled: return nil
        case .failed(let why): return why
        }
    }

    func signOutOfChatGPT() async {
        await chatGPT.signOut()
        if providerSettings?.kind == .chatgpt { providerSettings = nil }
    }

    func day(_ date: Date) -> HealthDay? { try? store?.healthDay(on: date) }

    // MARK: logging

    @discardableResult
    func logDose(_ product: HealthProduct, slot: String?, status: DoseStatus = .taken,
                 confirmedWebDoses: [WebDose]? = nil, at: Date? = nil) -> Bool {
        guard let store else { return false }
        do {
            try store.saveDose(productID: product.id, slot: slot, at: at ?? logTime, status: status,
                               confirmedWebDoses: confirmedWebDoses)
        } catch {
            reload()
            banner = "Dose wasn't logged. Check Today for the latest entries."
            return false
        }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        reload()
        Task { await sync(force: true) }
        return true
    }

    /// From a reminder's Taken/Skip. Doses logged meanwhile are left alone. A late answer counts on the reminder's day.
    func logSlot(_ slot: String, products ids: [String], status: DoseStatus, due: Date) {
        guard let day = day(due) else { return }
        let at = Calendar.current.isDate(due, inSameDayAs: Date()) ? Date() : due
        let products = day.products.filter { ids.contains($0.id) && $0.plannedSlots.contains(slot) }
        if products.contains(where: {
            if case .review = day.doseState(productID: $0.id, slot: slot) { return true }
            return false
        }) {
            banner = "Open NOOP to review an entry from Soma."
        }
        let open = products.filter {
            if case .open = day.doseState(productID: $0.id, slot: slot) { return true }
            return false
        }
        guard let store, !open.isEmpty else { return }
        for p in open {
            do { try store.saveDose(productID: p.id, slot: slot, at: at, status: status) }
            catch { banner = "A reminder entry wasn't saved. Check Today." }
        }
        reload()
        Task { await sync(force: true) }
    }

    /// For "Log dose" (NFC tag, Action button). Returns what to say back.
    public func logFromShortcut(_ productID: String) -> String {
        reload()
        guard let today else { return "The log couldn't open." }
        let name = today.products.first { $0.id == productID }?.name ?? "It"
        let now = Date()
        let time = now.formatted(date: .omitted, time: .shortened)
        switch DoseShortcut.decide(productID: productID, day: today, now: now, settings: reminderSettings) {
        case .unknown:
            return "That isn't on your list any more."
        case .alreadyDone(let at):
            return "\(name) is already logged today" + (at.map { ", \($0.formatted(date: .omitted, time: .shortened))." } ?? ".")
        case .asNeeded:
            guard let p = today.products.first(where: { $0.id == productID }) else { return "Not logged." }
            guard logDose(p, slot: nil, at: now) else { return "Dose wasn't logged. Check Today." }
            return "\(name) logged, \(time)."
        case .slot(let slot):
            guard let p = today.products.first(where: { $0.id == productID }) else { return "Not logged." }
            guard logDose(p, slot: slot, at: now) else { return "Dose wasn't logged. Check Today." }
            return "\(name) (\(slot.slotTitle.lowercased())) logged, \(time)."
        case .review:
            return "Dose wasn't logged. Open NOOP to review the Soma entry for \(name)."
        }
    }

    // MARK: reminders

    let reminders = Reminders()
    private var reminderTask: Task<Void, Never>?

    /// Slots on the medicine or supplement list, in the order of the day.
    func reminderSlots(_ kind: ProductKind) -> [String] {
        var seen: [String] = []
        for p in today?.products ?? [] where p.kind == kind { for s in p.plannedSlots where !seen.contains(s) { seen.append(s) } }
        return seen.sorted { ReminderSettings.usualMinutes($0) < ReminderSettings.usualMinutes($1) }
    }

    var reminderSettings: ReminderSettings {
        get { store.flatMap { try? $0.kv(ReminderSettings.kvKey) }.flatMap { try? JSONDecoder().decode(ReminderSettings.self, from: Data($0.utf8)) } ?? ReminderSettings() }
        set {
            try? store?.setKV(ReminderSettings.kvKey, String(decoding: (try? JSONEncoder().encode(newValue)) ?? Data(), as: UTF8.self))
            objectWillChange.send()
            rescheduleReminders()
        }
    }

    func rescheduleReminders() {
        guard let today, !demo else { return }
        let plan = ReminderPlan.schedule(now: Date(), today: today, settings: reminderSettings)
        let previous = reminderTask
        previous?.cancel()
        reminderTask = Task {
            // Notification-center operations suspend. Finish the previous replacement before starting this one.
            await previous?.value
            guard !Task.isCancelled else { return }
            await reminders.reschedule(plan)
        }
    }

    func remove(_ entry: DisplayHealthEntry) {
        guard canChange(entry) else { return }
        save(entry.deletion, deleted: true, replacing: entry.rejectedVersion)
    }

    /// One symptom per kind per day (the shown day unless given): sets its severity, or removes it with nil.
    func setSymptom(_ type: HealthType, on chosen: Date? = nil, severity: Int?, text: String? = nil) {
        let date = chosen ?? selection.day
        let fallback = type == .migraine ? "Migraine" : "Ill"
        let label = text?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let existing = day(date)?.entries.first { $0.value.type == type }
        switch (existing, severity) {
        case (nil, nil): return
        case (let e?, nil): remove(e)
        case (let e?, let s?):
            guard canChange(e) else { return }
            var entry = e.editable
            entry.data.severity = s
            if text != nil { entry.data.text = label ?? fallback }
            save(entry, replacing: e.rejectedVersion)
        case (nil, let s?):
            let noon = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: date) ?? date
            var entry = HealthEntry(type: type, at: min(noon, Date()))
            entry.data.text = label ?? fallback
            entry.data.severity = s
            save(entry)
        }
    }

    /// Saves a new weigh-in, or changes `old`.
    func logWeight(_ kg: Double, at: Date, replacing old: DisplayHealthEntry? = nil) -> Bool {
        if let old, !canChange(old) { return false }
        var entry = old?.editable ?? HealthEntry(type: .weight, at: at)
        entry.data.kg = kg
        entry.data.at = min(at, Date())
        return save(entry, replacing: old?.rejectedVersion)
    }

    func logNote(_ text: String, at: Date, replacing old: DisplayHealthEntry? = nil) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if let old, !canChange(old) { return false }
        var entry = old?.editable ?? HealthEntry(type: .note, at: at)
        entry.data.text = trimmed
        entry.data.at = min(at, Date())
        return save(entry, replacing: old?.rejectedVersion)
    }

    /// The medicine or supplement list, for the two shortcuts. nil = both.
    public func products(_ kind: ProductKind?) -> [(id: String, name: String)] {
        reload()
        return (today?.products ?? []).filter { kind == nil || $0.kind == kind }.map { ($0.id, $0.name) }
    }

    @discardableResult
    private func save(_ entry: HealthEntry, deleted: Bool = false, replacing: Int? = nil) -> Bool {
        guard let store else { return false }
        do { try store.saveHealth(entry, deleted: deleted, replacingVersion: replacing) } catch {
            banner = "Couldn't save: \(error.localizedDescription)"
            return false
        }
        reload()
        Task { await sync(force: true) }
        return true
    }

    // MARK: sync

    var hasToken: Bool { secrets.get(SyncConfig.tokenKey) != nil }
    @Published private(set) var connection: SomaConnection.Result?
    @Published private(set) var checking = false
    @Published private(set) var hasLocalChanges = false
    private var candidate: String?
    private var checkTask: Task<Void, Never>?
    private var syncRequested = false
    private var lastStrapSync: Date?
    private var connectionVersion = 0

    /// Soma's page for one calendar day (YYYY-MM-DD).
    func dayURL(_ day: String) -> URL {
        let base = store.map { SyncConfig.load(store: $0, secrets: secrets).baseURL } ?? SyncConfig.defaultBaseURL
        return URL(string: "/day/\(day)", relativeTo: base)?.absoluteURL ?? base
    }

    var settingsURL: URL {
        let base = store.map { SyncConfig.load(store: $0, secrets: secrets).baseURL } ?? SyncConfig.defaultBaseURL
        return URL(string: "/settings", relativeTo: base)!.absoluteURL
    }

    func connect(_ token: String) {
        guard let store, !checking else { return }
        let base = SyncConfig.load(store: store, secrets: secrets).baseURL
        candidate = token
        checking = true
        connection = nil
        checkTask = Task {
            let result = await SomaConnection.connect(token, base: base, secrets: secrets, transport: transport)
            guard !Task.isCancelled else { return }
            checking = false
            connection = result
            checkTask = nil
            if result != .offline && result != .failed { candidate = nil }
            if result == .connected || result == .existing {
                connectionVersion += 1
                lastSync = nil
                await sync(force: true)
            }
        }
    }

    func retryConnection() {
        if let candidate { connect(candidate) }
    }

    func cancelConnection() {
        checkTask?.cancel()
        checkTask = nil
        candidate = nil
        checking = false
        connection = nil
    }

    func decideRefused(_ id: String, delete: Bool) {
        guard let store else { return }
        do {
            if delete { try store.deleteRefused(id) } else { try store.keepRefused(id) }
        } catch {
            banner = "Couldn't save that choice: \(error.localizedDescription)"
        }
        reload()
    }

    var syncError: SyncError? {
        if lastSync?.healthError == .unauthorized || lastSync?.error == .unauthorized { return .unauthorized }
        return lastSync?.healthError ?? lastSync?.error
    }

    func setTime(_ entry: DisplayHealthEntry, to at: Date) {
        guard canChange(entry) else { return }
        var changed = entry.editable
        changed.data.at = min(at, Date())
        save(changed, replacing: entry.rejectedVersion)
    }

    private func canChange(_ entry: DisplayHealthEntry) -> Bool {
        guard !entry.conflict,
              let outstanding = try? store?.healthReviewEntries(),
              !outstanding.contains(where: { $0.id == entry.id }) else {
            reload()
            banner = "Review the latest Soma and iPhone versions before changing this entry."
            return false
        }
        return true
    }

    /// Adds what Soma has and this phone lacks. Never removes or overwrites anything here.
    func restoreFromSoma() async {
        guard let store, let photos, !demo, hasToken, !syncing else { return }
        syncing = true
        defer { syncing = false }
        let config = SyncConfig.load(store: store, secrets: secrets)
        let engine = SyncEngine(store: store, api: SyncAPI(config: config, transport: transport), photos: photos)
        do {
            let n = try await engine.restore(force: false)
            reload()
            banner = n == 0 ? "Nothing to copy. This phone already has everything in Soma." : "Copied from Soma."
        } catch {
            let why = (error as? SyncError)?.message ?? error.localizedDescription
            banner = "Couldn't copy from Soma. \(why)\(error as? SyncError == .localChanges ? " Wait until everything is sent, then try again." : "")"
        }
    }

    func sync(force: Bool) async {
        guard let store, let photos, !demo, hasToken else { return }
        guard !syncing else {
            if force { syncRequested = true }
            return
        }
        syncing = true
        let version = connectionVersion
        let config = SyncConfig.load(store: store, secrets: secrets)
        // Reading and comparing the strap's data is heavy, so not after every tap.
        let strapDue = lastStrapSync.map { Date().timeIntervalSince($0) > 15 * 60 } ?? true
        let reader = strapDue ? NOOPDataReader.defaultURL().map { NOOPDataReader(databaseURL: $0) } : nil
        let engine = SyncEngine(store: store, api: SyncAPI(config: config, transport: transport), reader: reader, photos: photos)
        let report = await engine.syncAll(force: force) { [weak self] in
            guard let self else { return }
            await MainActor.run {
                if self.connectionVersion == version { self.reload() }
            }
        }
        if reader != nil, report.finishedAt != nil { lastStrapSync = Date() }
        if !report.skipped && version == connectionVersion && config.token == secrets.get(SyncConfig.tokenKey) {
            lastSync = report
            if report.healthSent > 0 || report.photos > 0 || report.sent.values.contains(where: { $0 > 0 }) {
                lastDelivery = Date()
            }
        }
        reload()
        syncing = false
        if syncRequested {
            syncRequested = false
            await sync(force: true)
        }
    }
}

extension String {
    /// "morning" -> "Morning"; the list's slot names are lower case.
    var slotTitle: String { prefix(1).uppercased() + dropFirst() }
}

enum ImageTools {
    /// At most ~1.5 megapixels, JPEG quality 0.7 (about 150-400 KB).
    static func downscaledJPEG(_ image: UIImage, maxPixels: CGFloat = 1_500_000) -> Data? {
        let w = image.size.width * image.scale, h = image.size.height * image.scale
        guard w > 0, h > 0 else { return nil }
        let factor = min(1, (maxPixels / (w * h)).squareRoot())
        let size = CGSize(width: (w * factor).rounded(), height: (h * factor).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
            .jpegData(compressionQuality: 0.7)
    }
}

enum PhotoTime {
    /// When a picked photo was taken, from its EXIF data. Nil if it doesn't say.
    static func taken(_ data: Data) -> Date? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any],
              let text = exif[kCGImagePropertyExifDateTimeOriginal] as? String else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return f.date(from: text)
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
#endif
