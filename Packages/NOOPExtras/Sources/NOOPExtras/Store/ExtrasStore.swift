import Foundation
import GRDB

/// What `GET /api/v1/restore/extras` returns.
public struct RestoreSnapshot: Codable, Equatable, Sendable {
    public struct Photo: Codable, Equatable, Sendable { public var id: String; public var sha256: String }
    public var foods: [SyncRecord]
    public var meals: [SyncRecord]
    public var targets: [SyncRecord]
    public var entries: [SyncRecord]
    public var photos: [Photo]
    public var healthEntries: [HealthEntry]?
    var products: [HealthProduct]?
    var corrections: [HealthCorrection]?
    var webDoses: [WebDose]?
    var features: [String]?
    var weights: WeightList?
    var intake: IntakeList?
    var expenditure: ExpenditureField?
    var coach: CoachField?

    public init(foods: [SyncRecord], meals: [SyncRecord], targets: [SyncRecord], entries: [SyncRecord],
                photos: [Photo] = []) {
        self.foods = foods; self.meals = meals; self.targets = targets; self.entries = entries; self.photos = photos
    }

    enum CodingKeys: String, CodingKey { case foods, meals, targets, entries = "food_entries", photos,
        healthEntries = "health_entries", products, corrections, webDoses = "web_doses", features, weights, intake, expenditure, coach }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        foods = try c.decode([SyncRecord].self, forKey: .foods)
        meals = try c.decode([SyncRecord].self, forKey: .meals)
        targets = try c.decode([SyncRecord].self, forKey: .targets)
        entries = try c.decode([SyncRecord].self, forKey: .entries)
        photos = try c.decode([Photo].self, forKey: .photos)
        healthEntries = try c.decodeIfPresent([HealthEntry].self, forKey: .healthEntries)
        products = try c.decodeIfPresent([HealthProduct].self, forKey: .products)
        corrections = try c.decodeIfPresent([HealthCorrection].self, forKey: .corrections)
        webDoses = try c.decodeIfPresent([WebDose].self, forKey: .webDoses)
        features = try c.decodeIfPresent([String].self, forKey: .features)
        weights = try? c.decodeIfPresent(WeightList.self, forKey: .weights)
        intake = try? c.decodeIfPresent(IntakeList.self, forKey: .intake)
        expenditure = c.contains(.expenditure) ? try? c.decode(ExpenditureField.self, forKey: .expenditure) : nil
        coach = c.contains(.coach) ? try? c.decode(CoachField.self, forKey: .coach) : nil
        if healthEntries != nil || products != nil || corrections != nil {
            guard healthEntries != nil, products != nil, corrections != nil else { throw SyncError.invalidResponse }
        }
    }
}

public struct QuarantinedRecord: Equatable, Sendable {
    public var kind: String
    public var id: String
    public var error: String
    public var at: Date
}

public struct DayTotals: Equatable, Sendable {
    public var logged: Nutrients
    /// Photos awaiting estimation, manual entry or confirmation.
    public var pendingCount: Int

    public init(logged: Nutrients, pendingCount: Int) {
        self.logged = logged; self.pendingCount = pendingCount
    }
}

/// All reads and writes of the extras database.
public final class ExtrasStore: @unchecked Sendable {
    public let db: DatabaseQueue
    let now: () -> Date

    public init(db: DatabaseQueue, now: @escaping () -> Date = Date.init) {
        self.db = db
        self.now = now
    }

    static func table(_ kind: SyncKind) -> String? {
        switch kind {
        case .foods: return "food"
        case .meals: return "savedMeal"
        case .targets: return "targets"
        case .food_entries: return "entry"
        default: return nil
        }
    }

    // MARK: generic row helpers

    private func encode<T: Encodable>(_ v: T) throws -> String {
        String(decoding: try ExtrasCodec.dbEncoder.encode(v), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ t: T.Type, _ json: String) throws -> T {
        try ExtrasCodec.dbDecoder.decode(T.self, from: Data(json.utf8))
    }

    private func upsert(_ db: Database, table: String, id: String, json: String, updatedAt: Date, deleted: Bool,
                        dirty: Bool = true, extra: [String: DatabaseValueConvertible?] = [:]) throws {
        var cols = ["id", "json", "updatedAt", "deleted", "dirty"]
        var vals: [DatabaseValueConvertible?] = [id, json, updatedAt.timeIntervalSince1970, deleted, dirty]
        for (k, v) in extra.sorted(by: { $0.key < $1.key }) { cols.append(k); vals.append(v) }
        let placeholders = Array(repeating: "?", count: cols.count).joined(separator: ", ")
        let updates = cols.dropFirst().map { "\($0) = excluded.\($0)" }.joined(separator: ", ")
        try db.execute(sql: "INSERT INTO \(table) (\(cols.joined(separator: ", "))) VALUES (\(placeholders)) "
                         + "ON CONFLICT(id) DO UPDATE SET \(updates)",
                       arguments: StatementArguments(vals))
    }

    // MARK: foods

    public func save(_ food: Food) throws {
        var f = food
        f.updatedAt = now()
        try db.write { db in
            let last = try Double.fetchOne(db, sql: "SELECT lastUsedAt FROM food WHERE id = ?", arguments: [f.id])
            try upsert(db, table: "food", id: f.id, json: encode(f), updatedAt: f.updatedAt, deleted: f.deleted,
                       extra: ["barcode": f.barcode, "favourite": f.favourite, "lastUsedAt": last])
        }
    }

    public func food(id: String) throws -> Food? {
        try db.read { db in
            try String.fetchOne(db, sql: "SELECT json FROM food WHERE id = ? AND NOT deleted", arguments: [id])
                .map { try decode(Food.self, $0) }
        }
    }

    public func food(barcode: String) throws -> Food? {
        try db.read { db in
            try String.fetchOne(db, sql: "SELECT json FROM food WHERE barcode = ? AND NOT deleted ORDER BY updatedAt DESC",
                                arguments: [barcode]).map { try decode(Food.self, $0) }
        }
    }

    public func recentFoods(limit: Int) throws -> [Food] {
        try db.read { db in
            try String.fetchAll(db, sql: "SELECT json FROM food WHERE NOT deleted AND lastUsedAt IS NOT NULL "
                                       + "ORDER BY lastUsedAt DESC LIMIT ?", arguments: [limit])
                .map { try decode(Food.self, $0) }
        }
    }

    public func favourites() throws -> [Food] {
        try db.read { db in
            try String.fetchAll(db, sql: "SELECT json FROM food WHERE NOT deleted AND favourite ORDER BY json")
                .map { try decode(Food.self, $0) }
                .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
    }

    public func setFavourite(foodId: String, _ fav: Bool) throws {
        guard var f = try food(id: foodId) else { return }
        f.favourite = fav
        try save(f)
    }

    // MARK: entries

    /// Oliver's own save or delete. One over a Soma correction replaces it: the newest deliberate edit wins.
    public func save(_ entry: FoodEntry) throws {
        try db.write { db in
            var e = entry
            // Saving or deleting over a Soma correction replaces it: the newest deliberate edit wins.
            let fixed = try Bool.fetchOne(db, sql: "SELECT 1 FROM foodFix WHERE kind = 'food_entries' AND id = ?",
                                          arguments: [e.id]) ?? false
            e.replacesFix = fixed ? true : nil
            try saveEntry(&e, in: db)
        }
    }

    private func saveEntry(_ e: inout FoodEntry, in db: Database) throws {
        // Items copied from several meals can share a legacy id. Keep the first, re-id later duplicates.
        var seen = Set<String>()
        for i in e.items.indices where !seen.insert(e.items[i].id).inserted {
            e.items[i].id = UUID().uuidString
            seen.insert(e.items[i].id)
        }
        e.checkPhotoDraftItems()
        e.updatedAt = now()
        try upsert(db, table: "entry", id: e.id, json: encode(e), updatedAt: e.updatedAt, deleted: e.deleted,
                   extra: ["at": e.at.timeIntervalSince1970, "status": e.status.rawValue])
        for foodId in Set(e.items.compactMap(\.foodId)) where !e.deleted {
            try db.execute(sql: "UPDATE food SET lastUsedAt = ? WHERE id = ?", arguments: [e.updatedAt.timeIntervalSince1970, foodId])
        }
    }

    private func decodeEntry(_ json: String) throws -> FoodEntry {
        var entry = try decode(FoodEntry.self, json)
        entry.checkPhotoDraftItems()
        return entry
    }

    private func readEntry(_ db: Database, id: String) throws -> FoodEntry? {
        try String.fetchOne(db, sql: "SELECT json FROM entry WHERE id = ?", arguments: [id]).map(decodeEntry)
    }

    /// Check the current row and write it in one transaction. A late provider reply must never
    /// overwrite a manual confirmation or revive a deleted photo.
    @discardableResult
    func updateEntry(id: String, _ change: (inout FoodEntry) -> Bool) throws -> FoodEntry? {
        try db.write { db in
            guard var e = try readEntry(db, id: id), !e.deleted else { return nil }
            guard change(&e) else { return nil }
            e.replacesFix = nil    // an automatic update (the estimate) is no deliberate edit: a Soma correction stays
            try saveEntry(&e, in: db)
            return e
        }
    }

    public func entry(id: String) throws -> FoodEntry? {
        try db.read { try readEntry($0, id: id) }
    }

    public func deleteEntry(id: String) throws {
        guard var e = try entry(id: id) else { return }
        e.deleted = true
        try save(e)
    }

    /// Undo for a swipe-delete: the tombstone becomes a live entry again (and syncs as an edit).
    public func undeleteEntry(id: String) throws {
        guard var e = try entry(id: id), e.deleted else { return }
        e.deleted = false
        try save(e)
    }

    public func entries(on day: Date, calendar: Calendar = .current) throws -> [FoodEntry] {
        let start = calendar.startOfDay(for: day)
        let end = calendar.date(byAdding: .day, value: 1, to: start)!
        // A phone edit not yet sent wins over Soma's older correction.
        return try db.read { db in
            try Row.fetchAll(db, sql: """
                SELECT e.json, f.json AS fix FROM entry e
                LEFT JOIN foodFix f ON f.kind = 'food_entries' AND f.id = e.id AND NOT e.dirty
                WHERE NOT e.deleted AND e.at >= ? AND e.at < ? ORDER BY e.at
                """, arguments: [start.timeIntervalSince1970, end.timeIntervalSince1970]).compactMap { row in
                var e = try decodeEntry(row["json"])
                guard let blob: Data = row["fix"] else { return e }
                let fix = try ExtrasCodec.dbDecoder.decode([String: JSONValue].self, from: blob)
                if fix["hidden"] == .bool(true) { return nil }
                var n = e.totals
                if let v = fix["kcal"]?.doubleValue { n.kcal = v }
                if let v = fix["proteinG"]?.doubleValue { n.proteinG = v }
                if let v = fix["carbsG"]?.doubleValue { n.carbsG = v }
                if let v = fix["fatG"]?.doubleValue { n.fatG = v }
                e.somaTotals = n
                e.somaHasKcal = fix["kcal"]?.doubleValue != nil
                return e
            }
        }
    }

    public func dayTotals(on day: Date, calendar: Calendar = .current) throws -> DayTotals {
        let all = try entries(on: day, calendar: calendar)
        let logged = all.filter(\.isCounted)
        return DayTotals(logged: logged.reduce(.zero) { $0 + $1.shownTotals },
                         pendingCount: all.count - logged.count)
    }

    /// Every meal not counted yet, from any day: waiting to be read, waiting for a check, or failed.
    public func unloggedEntries() throws -> [FoodEntry] {
        try db.read { db in
            try String.fetchAll(db, sql: "SELECT json FROM entry WHERE NOT deleted AND status IN ('pending', 'failed') ORDER BY at DESC")
                .map(decodeEntry)
        }
    }

    public func pendingEntries() throws -> [FoodEntry] {
        try db.read { db in
            try String.fetchAll(db, sql: "SELECT json FROM entry WHERE NOT deleted AND status = 'pending' ORDER BY at")
                .map(decodeEntry)
                .filter(\.needsEstimate)
        }
    }

    /// Keep the first estimate for review. A manual entry made during the request wins.
    @discardableResult
    public func applyEstimate(_ est: FoodEstimate, items linked: [EntryItem]? = nil, to entryId: String,
                              provider: String, model: String) throws -> FoodEntry? {
        let items = (linked ?? est.items.map(\.entryItem)).map { $0.checkedTableDraftItem() }
        guard !items.isEmpty, items.count == est.items.count, items.allSatisfy(\.isValidDraftPortion) else { return nil }
        return try updateEntry(id: entryId) { e in
            guard e.aiOriginal == nil, e.needsEstimate || e.edited else { return false }
            e.aiOriginal = est
            e.aiProvider = provider
            e.aiModel = model
            if !e.edited {
                e.items = items
                e.confidence = est.confidence
                e.note = est.note.isEmpty ? nil : est.note
            } else if e.status == .pending {
                e.manualPhotoDraft = true
            }
            e.error = nil
            return true
        }
    }

    /// Confirm exactly the items shown, including a deliberate manual entry before any AI draft arrived.
    public func confirmPhoto(_ draft: FoodEntry, replacing original: FoodEntry? = nil) throws -> Bool {
        guard !draft.deleted, !draft.items.isEmpty, draft.items.allSatisfy(\.isValidPortion) else { return false }
        return try db.write { db in
            guard var e = try readEntry(db, id: draft.id), !e.deleted, e.method == .photo_ai, e.status != .logged,
                  original.map({ $0 == e }) ?? (e.aiOriginal == draft.aiOriginal),
                  !e.needsReview || e.manualPhotoDraft == true || draft.canConfirmTableDraft else { return false }

            // Confirming a match also remembers the table food for use in subsequent reviews.
            for var food in draft.items.compactMap(\.verifiedTableFood) {
                guard try Bool.fetchOne(db, sql: "SELECT 1 FROM food WHERE id = ?", arguments: [food.id]) == nil else {
                    continue
                }
                food.updatedAt = now()
                try upsert(db, table: "food", id: food.id, json: encode(food), updatedAt: food.updatedAt, deleted: false,
                           extra: ["favourite": food.favourite])
            }
            e.edited = e.edited || e.items != draft.items
            e.items = draft.items
            e.meal = draft.meal
            e.at = draft.at
            e.status = .logged
            e.error = nil
            try saveEntry(&e, in: db)
            return true
        }
    }

    // MARK: saved meals

    public func save(_ meal: SavedMeal) throws {
        var m = meal
        m.updatedAt = now()
        try db.write { db in
            try upsert(db, table: "savedMeal", id: m.id, json: encode(m), updatedAt: m.updatedAt, deleted: m.deleted)
        }
    }

    public func savedMeals() throws -> [SavedMeal] {
        try db.read { db in
            try String.fetchAll(db, sql: "SELECT json FROM savedMeal WHERE NOT deleted").map { try decode(SavedMeal.self, $0) }
                .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
    }

    @discardableResult
    public func logSavedMeal(_ meal: SavedMeal, at: Date, meal type: MealType) throws -> FoodEntry {
        let e = FoodEntry.new(at: at, meal: type, method: .search, items: meal.items)
        try save(e)
        return e
    }

    /// Copies one meal of a day (for example yesterday's breakfast) to `date`.
    @discardableResult
    public func copyMeal(from day: Date, meal: MealType, to date: Date, calendar: Calendar = .current) throws -> [FoodEntry] {
        let source = try entries(on: day, calendar: calendar).filter { $0.meal == meal && $0.status == .logged }
        return try source.map { old in
            var e = FoodEntry.new(at: date, meal: meal, method: old.method, items: old.items)
            e.photoId = nil
            try save(e)
            return e
        }
    }

    // MARK: targets

    public func targets() throws -> Targets? {
        try db.read { db in
            try String.fetchOne(db, sql: "SELECT json FROM targets WHERE id = 'default' AND NOT deleted")
                .map { try decode(Targets.self, $0) }
        }
    }

    public func save(_ targets: Targets) throws {
        var t = targets
        t.updatedAt = now()
        try db.write { db in
            try upsert(db, table: "targets", id: "default", json: encode(t), updatedAt: t.updatedAt, deleted: false)
        }
    }

    // MARK: sync bookkeeping

    private struct PhotoReviewPayload: Codable {
        let estimate: FoodEstimate
        let draftItems: [EntryItem]?
    }

    private func foodWireData(_ entry: FoodEntry) throws -> [String: JSONValue] {
        var wireEntry = entry
        var review: PhotoReviewPayload?
        if let estimate = entry.aiOriginal {
            if entry.needsReview && entry.items.contains(where: \.needsFoodMatch) {
                // Older clients can retry the saved photo. Giving them only the matched
                // rows would let them approve an incomplete draft.
                review = PhotoReviewPayload(estimate: estimate, draftItems: entry.items)
                wireEntry.items = []
                wireEntry.aiOriginal = nil
            } else if estimate.items.contains(where: \.identificationOnly) {
                review = PhotoReviewPayload(estimate: estimate, draftItems: nil)
                // Keep the older representation of AI provenance without any fabricated nutrients.
                wireEntry.aiOriginal?.items = []
            }
        }
        var data = try ExtrasCodec.data(wireEntry)
        if let review { data["photo_review"] = try .object(ExtrasCodec.data(review)) }
        data["photo_id"] = entry.photoId.map(JSONValue.string) ?? .null
        if entry.status == .logged { data["totals"] = try .object(ExtrasCodec.data(entry.totals)) }
        return data
    }

    /// Records changed since they were last accepted by the server.
    public func dirty(kind: SyncKind) throws -> [SyncRecord] {
        guard let table = Self.table(kind) else { return [] }
        let rows = try db.read { db in
            try Row.fetchAll(db, sql: "SELECT id, json, updatedAt, deleted FROM \(table) WHERE dirty ORDER BY updatedAt")
        }
        return try rows.map { row in
            let id: String = row["id"], json: String = row["json"]
            let updatedAt = Date(timeIntervalSince1970: row["updatedAt"])
            let deleted: Bool = row["deleted"]
            var data: [String: JSONValue]
            switch kind {
            case .foods: data = try ExtrasCodec.data(decode(Food.self, json))
            case .meals: data = try ExtrasCodec.data(decode(SavedMeal.self, json))
            case .targets: data = try ExtrasCodec.data(decode(Targets.self, json))
            default: data = try foodWireData(decodeEntry(json))
            }
            return SyncRecord(id: id, updatedAt: updatedAt, deleted: deleted, data: data)
        }
    }

    /// Clears `dirty` for records the server accepted, unless they changed again after being sent.
    public func markSynced(kind: SyncKind, records: [SyncRecord]) throws {
        guard let table = Self.table(kind) else { return }
        try db.write { db in
            for r in records {
                try db.execute(sql: "UPDATE \(table) SET dirty = 0 WHERE id = ? AND updatedAt <= ?",
                               arguments: [r.id, r.updatedAt.timeIntervalSince1970])
            }
        }
    }

    public func quarantine(kind: SyncKind, id: String, error: String, payload: String) throws {
        try db.write { db in
            try db.execute(sql: "INSERT OR REPLACE INTO quarantine (kind, id, error, payload, at) VALUES (?, ?, ?, ?, ?)",
                           arguments: [kind.rawValue, id, error, payload, now().timeIntervalSince1970])
        }
    }

    public func quarantined() throws -> [QuarantinedRecord] {
        try db.read { db in
            try Row.fetchAll(db, sql: "SELECT kind, id, error, at FROM quarantine ORDER BY at DESC").map {
                QuarantinedRecord(kind: $0["kind"], id: $0["id"], error: $0["error"],
                                  at: Date(timeIntervalSince1970: $0["at"]))
            }
        }
    }

    func unquarantine(kind: SyncKind, id: String) throws {
        try db.write { try $0.execute(sql: "DELETE FROM quarantine WHERE kind = ? AND id = ?", arguments: [kind.rawValue, id]) }
    }

    /// "Retry rejected records": queue every quarantined record to be sent again on the next sync.
    public func requeueQuarantined() throws {
        try db.write { db in
            for row in try Row.fetchAll(db, sql: "SELECT kind, id FROM quarantine") {
                let kindRaw: String = row["kind"], id: String = row["id"]
                if let kind = SyncKind(rawValue: kindRaw), let table = Self.table(kind) {
                    try db.execute(sql: "UPDATE \(table) SET dirty = 1 WHERE id = ?", arguments: [id])
                } else {
                    try db.execute(sql: "DELETE FROM syncLedger WHERE kind = ? AND id = ?", arguments: [kindRaw, id])
                }
            }
            try db.execute(sql: "DELETE FROM quarantine")
        }
    }

    public func clearQuarantine() throws {
        try db.write { try $0.execute(sql: "DELETE FROM quarantine") }
    }

    public func kv(_ key: String) throws -> String? {
        try db.read { try String.fetchOne($0, sql: "SELECT value FROM kv WHERE key = ?", arguments: [key]) }
    }

    public func setKV(_ key: String, _ value: String?) throws {
        try db.write { db in
            if let value {
                try db.execute(sql: "INSERT OR REPLACE INTO kv (key, value) VALUES (?, ?)", arguments: [key, value])
            } else {
                try db.execute(sql: "DELETE FROM kv WHERE key = ?", arguments: [key])
            }
        }
    }

    /// True if anything owned by extras hasn't reached the server yet.
    public func hasUnsyncedChanges() throws -> Bool {
        try db.read { try hasDirtyRows($0) }
    }

    private func hasDirtyRows(_ db: Database) throws -> Bool {
        for table in ["food", "entry", "savedMeal", "targets", "healthEntry"] {
            if try Int.fetchOne(db, sql: "SELECT 1 FROM \(table) WHERE dirty LIMIT 1") != nil { return true }
        }
        // An isolated 422 clears the dirty flag until retry, but is still local-only.
        return try Int.fetchOne(db, sql: """
            SELECT 1 FROM quarantine WHERE kind IN ('foods','meals','targets','food_entries') LIMIT 1
            """) != nil
    }

    /// Adds what a server snapshot has and this phone lacks (new or reset phone). Restored rows are clean.
    /// Insert-only: a row that already exists here, synced or not, is left alone, and nothing is deleted.
    public func replaceAll(fromRestore snap: RestoreSnapshot, force: Bool = true) throws {
        try db.write { db in
            // A save can race the network request. Check again inside the transaction.
            if !force, try hasDirtyRows(db) { throw SyncError.localChanges }
            try restoreHealth(db, snap)
            func missing(_ table: String, _ id: String) throws -> Bool {
                try Int.fetchOne(db, sql: "SELECT 1 FROM \(table) WHERE id = ?", arguments: [id]) == nil
            }
            for r in snap.foods where try missing("food", r.id) {
                var f = try ExtrasCodec.decode(Food.self, from: r.data)
                f.id = r.id; f.updatedAt = r.updatedAt
                try upsert(db, table: "food", id: f.id, json: encode(f), updatedAt: r.updatedAt, deleted: false,
                           dirty: false, extra: ["barcode": f.barcode, "favourite": f.favourite, "lastUsedAt": nil])
            }
            for r in snap.meals where try missing("savedMeal", r.id) {
                var m = try ExtrasCodec.decode(SavedMeal.self, from: r.data)
                m.id = r.id; m.updatedAt = r.updatedAt
                try upsert(db, table: "savedMeal", id: m.id, json: encode(m), updatedAt: r.updatedAt, deleted: false, dirty: false)
            }
            for r in snap.targets where try missing("targets", "default") {
                var t = try ExtrasCodec.decode(Targets.self, from: r.data)
                t.updatedAt = r.updatedAt
                try upsert(db, table: "targets", id: "default", json: encode(t), updatedAt: r.updatedAt, deleted: false, dirty: false)
            }
            for r in snap.entries where try missing("entry", r.id) {
                var e = try ExtrasCodec.decode(FoodEntry.self, from: r.data)
                e.id = r.id; e.updatedAt = r.updatedAt
                if case .object(let payload) = r.data["photo_review"], e.method == .photo_ai {
                    let review = try ExtrasCodec.decode(PhotoReviewPayload.self, from: payload)
                    e.aiOriginal = review.estimate
                    if e.status == .pending, let items = review.draftItems {
                        e.items = items
                    }
                }
                e.checkPhotoDraftItems()
                try upsert(db, table: "entry", id: e.id, json: encode(e), updatedAt: r.updatedAt, deleted: false,
                           dirty: false, extra: ["at": e.at.timeIntervalSince1970, "status": e.status.rawValue])
            }
        }
    }
}
