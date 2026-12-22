import Foundation
import GRDB

public enum HealthLogError: LocalizedError {
    case invalid, stale, doseAlreadyLogged, reviewWebDose
    public var errorDescription: String? {
        switch self {
        case .invalid: return "Check the date and required fields."
        case .stale: return "This entry changed. Close it and open the latest copy."
        case .doseAlreadyLogged: return "This slot already has a dose record."
        case .reviewWebDose: return "Review the latest Soma dose records on Today."
        }
    }
}

public struct RefusedHealth: Identifiable, Sendable {
    public let entry: HealthEntry
    public let reason: String
    public var id: String { entry.id }
}

extension ExtrasStore {
    private func writeHealth(_ db: Database, _ entry: HealthEntry, dirty: Bool) throws {
        guard healthID(entry.id), entry.data.version > 0, entry.data.valid else { throw HealthLogError.invalid }
        let blob = try ExtrasCodec.dbEncoder.encode(entry)
        try db.execute(sql: "INSERT OR REPLACE INTO healthEntry (id, at, version, dirty, json) VALUES (?, ?, ?, ?, ?)",
                       arguments: [entry.id, entry.data.at.timeIntervalSince1970, entry.data.version, dirty, blob])
    }

    private func healthEntry(_ db: Database, id: String) throws -> HealthEntry? {
        try Data.fetchOne(db, sql: "SELECT json FROM healthEntry WHERE id = ?", arguments: [id])
            .map { try ExtrasCodec.dbDecoder.decode(HealthEntry.self, from: $0) }
    }

    @discardableResult
    public func saveHealth(_ entry: HealthEntry, deleted: Bool = false, replacingVersion: Int? = nil,
                            calendar: Calendar = .current) throws -> HealthEntry {
        try db.write { db in
            let existing = try healthEntry(db, id: entry.id)
            let rejected = try Int.fetchOne(db, sql: "SELECT rejectedVersion FROM healthEntry WHERE id = ?", arguments: [entry.id])
            let previous = max(entry.data.version, rejected ?? 0)
            guard rejected == replacingVersion, (existing?.data.version ?? 0) == entry.data.version, previous < Int.max,
                  existing == nil || existing?.data.type == entry.data.type else { throw HealthLogError.stale }
            if rejected == nil, let existing, existing.data == entry.data, existing.deleted == deleted { return existing }
            var changed = entry
            changed.data.version = previous + 1
            changed.deleted = deleted
            changed.updatedAt = now()
            // Decided once per version and stored with it, so a retry sends identical data.
            changed.data.day = nil
            // Same rule as food: saving or deleting over a Soma correction replaces it (no "needs review").
            let fixed = try Bool.fetchOne(db, sql: "SELECT 1 FROM healthFix WHERE id = ?", arguments: [entry.id]) ?? false
            changed.data.replacesFix = fixed ? true : nil
            if changed.data.type == .illness || changed.data.type == .migraine,
               try Self.serverFeatures(db).contains("symptom_day") {
                let c = calendar.dateComponents([.year, .month, .day], from: changed.data.at)
                changed.data.day = String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
            }
            try writeHealth(db, changed, dirty: true)
            return changed
        }
    }

    static func serverFeatures(_ db: Database) throws -> Set<String> {
        let value = try String.fetchOne(db, sql: "SELECT value FROM kv WHERE key = 'serverFeatures'")
        return Set((value ?? "").split(separator: ",").map(String.init))
    }

    func dirtyHealth(readyOnly: Bool = false) throws -> [HealthEntry] {
        // Zero means a 409 without a usable server version. Retry to get the missing detail.
        let filter = readyOnly ? " AND COALESCE(rejectedVersion, 0) = 0" : ""
        return try db.read { db in
            try Data.fetchAll(db, sql: "SELECT json FROM healthEntry WHERE dirty" + filter + " ORDER BY id")
                .map { try ExtrasCodec.dbDecoder.decode(HealthEntry.self, from: $0) }
        }
    }

    public func healthDay(on day: Date, calendar: Calendar = .current) throws -> HealthDay {
        guard let interval = calendar.dateInterval(of: .day, for: day) else { throw HealthLogError.invalid }
        return try db.read { try readHealthDay($0, interval: interval) }
    }

    @discardableResult
    public func saveDose(productID: String, slot: String?, at: Date, status: DoseStatus,
                         confirmedWebDoses: [WebDose]? = nil, calendar: Calendar = .current) throws -> HealthEntry {
        guard let interval = calendar.dateInterval(of: .day, for: at) else { throw HealthLogError.invalid }
        return try db.write { db in
            let day = try readHealthDay(db, interval: interval)
            guard let product = day.products.first(where: { $0.id == productID }),
                  slot.map({ product.plannedSlots.contains($0) }) ?? product.asNeeded else {
                throw HealthLogError.invalid
            }
            let candidates = day.webDoseReview(productID: productID, slot: slot)
            if let confirmedWebDoses, confirmedWebDoses != candidates {
                throw HealthLogError.reviewWebDose
            }
            switch day.doseState(productID: productID, slot: slot) {
            case .open:
                break
            case .phone, .web:
                throw HealthLogError.doseAlreadyLogged
            case .review:
                guard confirmedWebDoses != nil else { throw HealthLogError.reviewWebDose }
                if let slot, candidates.contains(where: { $0.slot == slot })
                    || day.entries.contains(where: { $0.value.productID == productID && $0.value.slot == slot }) {
                    throw HealthLogError.doseAlreadyLogged
                }
            }
            var entry = HealthEntry(product: product, slot: slot, at: at, status: status)
            entry.updatedAt = now()
            entry.data.version = 1
            try writeHealth(db, entry, dirty: true)
            return entry
        }
    }

    private func readHealthDay(_ db: Database, interval: DateInterval) throws -> HealthDay {
        let list = try Row.fetchOne(db, sql: "SELECT * FROM healthList")
        let products = try list.map { try ExtrasCodec.dbDecoder.decode([HealthProduct].self, from: $0["products"]) } ?? []
        let refreshed = list.map { Date(timeIntervalSince1970: $0["refreshedAt"]) }
        let pending = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM healthEntry WHERE dirty") ?? 0
        let reviewDate = try Double.fetchOne(db, sql: """
            SELECT MIN(COALESCE(f.at, e.at)) FROM healthEntry e LEFT JOIN healthFix f ON f.id = e.id
            WHERE e.dirty AND e.rejectedVersion IS NOT NULL
            """).map(Date.init(timeIntervalSince1970:))
        let bounds = [interval.start.timeIntervalSince1970, interval.end.timeIntervalSince1970]
        let rows = try Row.fetchAll(db, sql: """
            SELECT e.json, e.rejectedVersion, f.json AS correction, COALESCE(f.at, e.at) AS effective
            FROM healthEntry e LEFT JOIN healthFix f ON f.id = e.id
            WHERE effective >= ? AND effective < ? ORDER BY effective, e.id
            """, arguments: StatementArguments(bounds))
        let entries = try rows.compactMap { row -> DisplayHealthEntry? in
            let source = try ExtrasCodec.dbDecoder.decode(HealthEntry.self, from: row["json"])
            let blob: Data? = row["correction"]
            let correction = try blob.map { try ExtrasCodec.dbDecoder.decode(HealthCorrection.self, from: $0) }
            return try DisplayHealthEntry(source, correction: correction, rejectedVersion: row["rejectedVersion"])
        }
        let webDoses = try Data.fetchAll(db, sql: """
            SELECT json FROM webDose WHERE at >= ? AND at < ? ORDER BY at, id
            """, arguments: StatementArguments(bounds))
            .map { try ExtrasCodec.dbDecoder.decode(WebDose.self, from: $0) }
        return HealthDay(entries: entries, webDoses: webDoses, products: products,
                         pending: pending, refreshedAt: refreshed, reviewDate: reviewDate)
    }

    // Only a complete, validated snapshot replaces the previous read layer. Undoing a fix
    // removes it from the response, so a merge would leave stale corrections in place.
    func cacheHealth(_ db: Database, _ reply: HealthReply) throws {
        guard Set(reply.products.map(\.id)).count == reply.products.count,
              Set(reply.corrections.map(\.id)).count == reply.corrections.count else { throw SyncError.invalidResponse }
        for product in reply.products {
            let slots = product.plannedSlots
            guard healthID(product.id), nonblank(product.name), product.asNeeded || !slots.isEmpty,
                  slots.allSatisfy({ nonblank($0) }), slots.count == Set(slots).count else { throw SyncError.invalidResponse }
        }
        try db.execute(sql: "DELETE FROM healthList")
        let products = try ExtrasCodec.dbEncoder.encode(reply.products)
        try db.execute(sql: "INSERT INTO healthList VALUES (?, ?)", arguments: [products, now().timeIntervalSince1970])
        try db.execute(sql: "DELETE FROM healthFix")
        for correction in reply.corrections {
            let correction = HealthCorrection(id: correction.id, fix: correction.usableFix)
            guard !correction.fix.isEmpty else { continue }
            let blob = try ExtrasCodec.dbEncoder.encode(correction)
            try db.execute(sql: "INSERT INTO healthFix VALUES (?, ?, ?)",
                           arguments: [correction.id, correction.at?.timeIntervalSince1970, blob])
        }
        if let webDoses = reply.webDoses {
            try cacheWebDoses(db, webDoses)
        }
        try db.execute(sql: "INSERT OR REPLACE INTO kv (key, value) VALUES ('serverFeatures', ?)",
                       arguments: [(reply.features ?? []).joined(separator: ",")])
        try cacheWeights(db, reply.weights)
        try cacheIntake(db, reply.intake)
        try cacheExpenditure(db, reply.expenditure)
        try cacheCoach(db, reply.coach)
    }

    func cacheWebDoses(_ db: Database, _ doses: [WebDose]) throws {
        guard doses.allSatisfy(\.valid), Set(doses.map(\.id)).count == doses.count else {
            throw SyncError.invalidResponse
        }
        // A missing field is legacy compatibility. A present array replaces the bounded
        // server snapshot, including records that were corrected or removed on Soma.
        try db.execute(sql: "DELETE FROM webDose")
        for dose in doses {
            let blob = try ExtrasCodec.dbEncoder.encode(dose)
            try db.execute(sql: "INSERT INTO webDose VALUES (?, ?, ?)",
                           arguments: [dose.id, dose.at.timeIntervalSince1970, blob])
        }
    }

    func foodFix(kind: String, id: String) throws -> [String: JSONValue]? {
        try db.read { db in
            try Data.fetchOne(db, sql: "SELECT json FROM foodFix WHERE kind = ? AND id = ?", arguments: [kind, id])
                .map { try ExtrasCodec.dbDecoder.decode([String: JSONValue].self, from: $0) }
        }
    }

    func rejectHealth(_ entry: HealthEntry, version: Int) throws {
        try db.write { db in
            try db.execute(sql: """
                UPDATE healthEntry SET rejectedVersion = MAX(COALESCE(rejectedVersion, 0), ?)
                WHERE id = ? AND version = ? AND dirty
                """, arguments: [version, entry.id, entry.data.version])
        }
    }

    func acceptHealth(_ reply: HealthReply, sent: [HealthEntry]) throws {
        try db.write { db in
            try cacheHealth(db, reply)
            // The whole list each time, so a correction undone in Soma disappears here too.
            try db.execute(sql: "DELETE FROM foodFix")
            for correction in reply.foodCorrections {
                let fix = correction.usableFix
                guard !fix.isEmpty else { continue }
                try db.execute(sql: "INSERT OR REPLACE INTO foodFix VALUES (?, ?, ?)",
                               arguments: [correction.kind, correction.id, ExtrasCodec.dbEncoder.encode(fix)])
            }
            for entry in sent {
                try db.execute(sql: "UPDATE healthEntry SET dirty = 0, rejectedVersion = NULL WHERE id = ? AND version = ?",
                               arguments: [entry.id, entry.data.version])
                // Soma refused this one: it stays on the phone, is not sent again, and waits for a decision.
                if let refusal = reply.rejected.first(where: { $0.id == entry.id }) {
                    try db.execute(sql: "INSERT OR REPLACE INTO healthRefused (id, version, reason, dismissed) VALUES (?, ?, ?, 0)",
                                   arguments: [entry.id, entry.data.version, refusal.reason])
                }
            }
        }
    }

    /// Entries Soma refused and the owner has not decided on yet (an edited entry is a new version and drops out).
    public func refusedHealth() throws -> [RefusedHealth] {
        try db.read { db in
            try Row.fetchAll(db, sql: """
                SELECT e.json, r.reason FROM healthRefused r JOIN healthEntry e ON e.id = r.id AND e.version = r.version
                WHERE NOT r.dismissed ORDER BY e.at, e.id
                """).map { RefusedHealth(entry: try ExtrasCodec.dbDecoder.decode(HealthEntry.self, from: $0["json"]), reason: $0["reason"]) }
        }
    }

    /// "Keep on phone": stays in the log, stops being listed.
    public func keepRefused(_ id: String) throws {
        try db.write { try $0.execute(sql: "UPDATE healthRefused SET dismissed = 1 WHERE id = ?", arguments: [id]) }
    }

    /// "Delete": only on this phone, since Soma never had this version.
    public func deleteRefused(_ id: String) throws {
        try db.write { db in
            try db.execute(sql: "DELETE FROM healthEntry WHERE id = ? AND id IN (SELECT id FROM healthRefused)", arguments: [id])
            try db.execute(sql: "DELETE FROM healthRefused WHERE id = ?", arguments: [id])
        }
    }

    // Older servers omit this whole section. Never truncate the journal, even on forced food restore.
    func restoreHealth(_ db: Database, _ snap: RestoreSnapshot) throws {
        guard let entries = snap.healthEntries, let products = snap.products, let corrections = snap.corrections else { return }
        guard Set(entries.map(\.id)).count == entries.count else { throw SyncError.invalidResponse }
        for entry in entries {
            if let old = try healthEntry(db, id: entry.id) {
                if try Bool.fetchOne(db, sql: "SELECT dirty FROM healthEntry WHERE id = ?", arguments: [entry.id]) == true {
                    continue
                }
                guard entry.data.type == old.data.type, entry.data.version >= old.data.version else {
                    throw SyncError.invalidResponse
                }
                if entry.data.version == old.data.version {
                    guard try ExtrasCodec.wireEncoder.encode(entry) == ExtrasCodec.wireEncoder.encode(old)
                    else { throw SyncError.invalidResponse }
                    continue
                }
            }
            try writeHealth(db, entry, dirty: false)
        }
        try cacheHealth(db, HealthReply(products: products, corrections: corrections,
                                         webDoses: snap.webDoses, features: snap.features, weights: snap.weights,
                                         intake: snap.intake, expenditure: snap.expenditure,
                                         coach: snap.coach))
    }
}
