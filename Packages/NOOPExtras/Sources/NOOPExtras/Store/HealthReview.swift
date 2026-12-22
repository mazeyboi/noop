import Foundation
import GRDB

public struct HealthReviewEntry: Identifiable, Sendable {
    public let entry: DisplayHealthEntry
    public let hiddenInSoma: Bool
    public var id: String { entry.id }
}

extension ExtrasStore {
    /// Includes acknowledged corrections and rejected records, including tombstones outside any day view.
    public func healthReviewEntries() throws -> [HealthReviewEntry] {
        try db.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT e.json, e.rejectedVersion, f.json AS correction
                FROM healthEntry e LEFT JOIN healthFix f ON f.id = e.id
                WHERE e.rejectedVersion IS NOT NULL OR f.id IS NOT NULL
                ORDER BY COALESCE(f.at, e.at), e.id
                """)
            return try rows.compactMap { row in
                let source = try ExtrasCodec.dbDecoder.decode(HealthEntry.self, from: row["json"])
                let blob: Data? = row["correction"]
                let correction = try blob.map { try ExtrasCodec.dbDecoder.decode(HealthCorrection.self, from: $0) }
                guard let entry = try DisplayHealthEntry(source, correction: correction, rejectedVersion: row["rejectedVersion"]),
                      entry.conflict else { return nil }
                return HealthReviewEntry(entry: entry, hiddenInSoma: correction?.fix["hidden"] == .bool(true))
            }
        }
    }

    /// Adds a synthetic symptom conflict to the in-memory simulator demonstration.
    public func seedHealthReviewDemo(now: Date = Date()) throws {
        let products = try healthDay(on: now).products
        var migraine = HealthEntry(type: .migraine, at: now)
        migraine.data.severity = 5
        migraine.data.text = "Migraine"
        let original = try saveHealth(migraine)
        let fix = HealthCorrection(id: original.id, fix: ["severity": .number(7), "conflict": .bool(true)])
        try acceptHealth(HealthReply(products: products, corrections: [fix]), sent: [original])
    }
}
