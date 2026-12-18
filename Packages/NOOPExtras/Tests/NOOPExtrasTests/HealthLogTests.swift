import Foundation
import GRDB
import XCTest
@testable import NOOPExtras

final class HealthLogTests: XCTestCase {
    let now = ExtrasCodec.parseWireDate("2026-12-17T10:00:00Z")!
    let productID = "01020304-0000-4040-8888-000000000001"
    var store: ExtrasStore!
    var transport: FakeTransport!
    var noop: FakeNOOP!
    var engine: SyncEngine!
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let products = """
    [{"id":"01020304-0000-4040-8888-000000000001","name":"A","kind":"medicine","amount":"5 mg",
      "as_needed":false,"slots":["AM","PM"]},
     {"id":"01020304-0000-4040-8888-000000000002","name":"B","kind":"supplement","amount":"","as_needed":true}]
    """

    override func setUpWithError() throws {
        store = try ExtrasStore(db: ExtrasDatabase.inMemory(), now: { [now] in now })
        transport = FakeTransport()
        noop = FakeNOOP()
        let config = SyncConfig(baseURL: URL(string: "https://example.test/api/v1")!, token: "tok")
        engine = try SyncEngine(store: store, api: SyncAPI(config: config, transport: transport),
                                reader: noop, photos: PhotoStore(directory: directory, store: store), now: { [now] in now })
    }

    override func tearDown() { try? FileManager.default.removeItem(at: directory) }

    func reply(_ corrections: String = "[]") -> FakeTransport.Reply {
        .http(200, Data(#"{"products":\#(products),"corrections":\#(corrections)}"#.utf8))
    }

    func testMigrationAndReopenPreserveFoodAndOfflineHealthEdits() throws {
        let url = directory.appendingPathComponent("test.sqlite")
        do {
            let db = try DatabaseQueue(path: url.path)
            try ExtrasDatabase.migrator.migrate(db, upTo: "v1")
            // what the v1 app wrote (today's save also reads foodFix, which v1 did not have)
            let e = FoodEntry.new(at: now, meal: .lunch, method: .quick_add)
            try db.write { try $0.execute(sql: "INSERT INTO entry (id, json, updatedAt, deleted, dirty, at, status) VALUES (?, ?, ?, 0, 1, ?, ?)",
                arguments: [e.id, String(decoding: try ExtrasCodec.dbEncoder.encode(e), as: UTF8.self),
                            e.updatedAt.timeIntervalSince1970, e.at.timeIntervalSince1970, e.status.rawValue]) }
        }
        let first = try ExtrasStore(db: ExtrasDatabase.open(at: url))
        var draft = HealthEntry(type: .weight, at: now)
        draft.data.kg = 76
        let entry = try first.saveHealth(draft)
        var changed = entry
        changed.data.kg = 76.4
        let saved = try first.saveHealth(changed)
        XCTAssertEqual(try first.saveHealth(saved).data.version, 2)
        XCTAssertThrowsError(try first.saveHealth(entry))
        let second = try ExtrasStore(db: ExtrasDatabase.open(at: url))
        XCTAssertEqual(try second.entries(on: now).count, 1)
        XCTAssertEqual(try second.dirtyHealth().first?.id, entry.id)
        XCTAssertEqual(try second.healthDay(on: now).entries.first?.value.kg, 76.4)
    }

    func testHealthValidation() throws {
        var entry = HealthEntry(type: .weight, at: now)
        for kg in [19.9, 300.1, Double.nan] {
            entry.data.kg = kg
            XCTAssertThrowsError(try store.saveHealth(entry))
        }
        for kind in [HealthType.illness, .migraine, .note] {
            var n = HealthEntry(type: kind, at: now)
            XCTAssertThrowsError(try store.saveHealth(n))
            n.data.text = "Symptoms"
            if kind != .note {
                n.data.severity = 11
                XCTAssertThrowsError(try store.saveHealth(n))
                n.data.severity = 3
            }
            try store.saveHealth(n)
        }
        XCTAssertEqual(try store.dirtyHealth().count, 3)
    }

    func testOldServerCannotBlockHRAndInvalidRepliesDoNotAcknowledge() async throws {
        let day = Calendar.current.startOfDay(for: now)
        noop.hr = ["w": [day: ("fp", [SyncRecord(id: "m", updatedAt: now, deleted: false, data: [:])])]]
        var e = HealthEntry(type: .weight, at: now)
        e.data.kg = 76.4
        try store.saveHealth(e)
        transport.replies = [.http(200, Data(#"{"applied":1}"#.utf8)), .http(404, Data()),
                             .http(200, Data(#"{"products":[]}"#.utf8)), .http(409, Data()), reply()]
        let result = await engine.syncAll(force: true)
        XCTAssertEqual(result.sent[.hr_minute], 1)
        XCTAssertNil(result.error)
        XCTAssertEqual(result.healthError, .http(404))
        XCTAssertEqual(transport.requests.map { $0.url!.path }, ["/api/v1/ingest/hr_minute", "/api/v1/health/sync"])
        guard transport.requests.count == 2 else { return }
        XCTAssertEqual(transport.body(1).path("records", 0, "data", "version") as? Int, 1)
        XCTAssertEqual(transport.body(1).path("records", 0, "data", "at") as? String, "2026-12-17T10:00:00.000Z")
        XCTAssertEqual(transport.body(1).path("records", 0, "id") as? String, e.id.lowercased())
        for error in [SyncError.invalidResponse, .http(409)] {
            let retry = await engine.syncAll(force: true)
            XCTAssertEqual(retry.healthError, error)
            XCTAssertEqual(try store.dirtyHealth().count, 1)
        }
        _ = await engine.syncAll(force: true)
        XCTAssertTrue(try store.dirtyHealth().isEmpty)
        XCTAssertEqual(transport.requests.last?.httpBody, transport.requests[1].httpBody)
    }

    func testAcknowledgementDoesNotClearEditMadeInFlight() async throws {
        var e = HealthEntry(type: .note, at: now)
        e.data.text = "Before"
        let saved = try store.saveHealth(e)
        transport.handler = { [unowned self] _ in
            var edit = saved
            edit.data.text = "After"
            do { try self.store.saveHealth(edit) } catch { XCTFail("\(error)") }
            return self.reply()
        }
        _ = await engine.syncAll(force: true)
        let pending = try XCTUnwrap(store.dirtyHealth().first)
        XCTAssertEqual(pending.data.text, "After")
        XCTAssertEqual(pending.data.version, 2)
        XCTAssertTrue(try store.hasUnsyncedChanges())
    }

    func testSeparateSlotsExtrasAndCorrectionsAreReadOnly() async throws {
        transport.replies = [reply()]
        _ = await engine.syncAll(force: true)
        let start = try store.healthDay(on: now)
        XCTAssertEqual(start.doses(.medicine).map(\.slot), ["AM", "PM"])
        XCTAssertTrue(start.doses(.supplement).isEmpty)
        let product = try XCTUnwrap(start.products.first)
        let a = try store.saveHealth(HealthEntry(product: product, slot: "AM", at: now, status: .taken))
        let b = try store.saveHealth(HealthEntry(product: product, slot: nil, at: now, status: .taken))
        XCTAssertNotEqual(a.id, b.id)
        XCTAssertEqual(start.planned.done, 0)
        let after = try store.healthDay(on: now).planned   // the extra dose is not one of the two planned ones
        XCTAssertEqual(after.done, 1)
        XCTAssertEqual(after.total, 2)
        let fixes = #"[{"id":"\#(a.id)","fix":{"status":"skipped","at":"2026-12-17T11:30:00Z"}}]"#
        transport.replies = [reply(fixes), reply(fixes)]
        _ = await engine.syncAll(force: true)
        let rows = try store.healthDay(on: now).doses(.medicine)
        XCTAssertEqual(rows.count, 3)
        let corrected = try XCTUnwrap(rows.first { $0.entry?.source.id == a.id }?.entry)
        XCTAssertEqual(corrected.value.status, .skipped)
        XCTAssertEqual(corrected.value.at, now.addingTimeInterval(5400))
        var edit = corrected.source
        edit.data.note = "More"
        let saved = try store.saveHealth(edit)
        _ = await engine.syncAll(force: true)
        let wire = transport.body(2)
        XCTAssertEqual(wire.path("records", 0, "data", "status") as? String, "taken")
        XCTAssertEqual(wire.path("records", 0, "data", "product_id") as? String, productID)
        XCTAssertEqual(wire.path("records", 0, "data", "note") as? String, "More")
        XCTAssertEqual(wire.path("records", 0, "data", "at") as? String, "2026-12-17T10:00:00.000Z")
        try store.saveHealth(saved, deleted: true)
        XCTAssertTrue(try store.healthDay(on: now).entries.contains { $0.conflict })
        let hidden = #"[{"id":"\#(a.id)","fix":{"conflict":true}},{"id":"\#(b.id)","fix":{"hidden":true}}]"#
        transport.replies = [reply(hidden), reply()]
        _ = await engine.syncAll(force: true)
        XCTAssertEqual(try store.healthDay(on: now).entries.map(\.conflict), [true])
        XCTAssertEqual(transport.body(3).path("records", 0, "deleted") as? Bool, true)
        XCTAssertEqual(transport.body(3).path("records", 0, "data", "version") as? Int, 3)
        _ = await engine.syncAll(force: true)
        XCTAssertEqual(try store.healthDay(on: now).entries.map(\.source.id), [b.id])
    }

    func testRestoreMergesAndOldServerDoesNotEraseHealthData() async throws {
        let id = "01020304-0000-4040-8888-000000000003"
        let snap = """
        {"foods":[],"food_entries":[],"targets":[],"meals":[],"photos":[],
         "products":\(products),"corrections":[{"id":"\(id)","fix":{"kg":72}}],
         "health_entries":[{"id":"\(id)","updated_at":"2026-12-17T10:00:00Z","deleted":false,
          "data":{"type":"weight","version":3,"kg":70,"at":"2026-12-17T10:00:00Z"}}]}
        """
        transport.replies = [.http(200, Data(snap.utf8)), .http(200, FakeServer().snapshot)]
        let count = try await engine.restore(force: false)
        XCTAssertEqual(count, 1)
        _ = try await engine.restore(force: false)
        let day = try store.healthDay(on: now)
        XCTAssertEqual(day.products.count, 2)
        XCTAssertTrue(try store.dirtyHealth().isEmpty)
        XCTAssertEqual(day.entries.first?.value.kg, 72)
        var edit = try XCTUnwrap(day.entries.first?.source)
        edit.data.kg = 74
        try store.saveHealth(edit)
        transport.replies = [.http(200, Data(snap.utf8))]
        _ = try await engine.restore(force: true)
        XCTAssertEqual(try store.dirtyHealth().first?.data.kg, 74)
        XCTAssertEqual(try store.dirtyHealth().first?.data.version, 4)
    }
}

final class HealthModelTests: XCTestCase {
    func testOnDemandDoseSnapshotsTheActualProduct() throws {
        let wire = #"{"id":"01020304-0000-4040-8888-000000000001","name":"A","kind":"medicine","amount":"5 mg","as_needed":true}"#
        let product = try JSONDecoder().decode(HealthProduct.self, from: Data(wire.utf8))
        let dose = HealthEntry(product: product, slot: nil, at: Date(), status: .taken)
        let encoded = try ExtrasCodec.data(dose.data)
        XCTAssertEqual(encoded["amount"], .string("5 mg"))
        XCTAssertNil(encoded["slot"])
        XCTAssertTrue(product.plannedSlots.isEmpty)
    }
}

extension HealthLogTests {
    func testConflictDoesNotBlockOtherPendingRows() async throws {
        var note = HealthEntry(type: .note, at: now)
        note.data.text = "Morning"
        try store.saveHealth(note)
        var weight = HealthEntry(type: .weight, at: now)
        weight.data.kg = 65
        try store.saveHealth(weight)
        transport.handler = { [unowned self] request in
            if String(decoding: request.httpBody ?? Data(), as: UTF8.self).contains(note.id) {
                return .http(409, Data())
            }
            return self.reply()
        }
        let result = await engine.syncAll(force: true)
        XCTAssertEqual(result.healthError, .http(409))
        XCTAssertEqual(result.healthSent, 1)
        XCTAssertEqual(try store.dirtyHealth().map(\.id), [note.id])
        let row = try store.healthDay(on: now).entries.first { $0.id == note.id }
        XCTAssertEqual(row?.conflict, true)
    }

    func testMalformedCorrectionDoesNotClearDirtyOrReplaceList() async throws {
        transport.replies = [reply()]
        _ = await engine.syncAll(force: true)
        var weight = HealthEntry(type: .weight, at: now)
        weight.data.kg = 65
        try store.saveHealth(weight)
        let bad = #"{"products":[],"corrections":[{"id":"\#(weight.id)","fix":{"status":"taken"}}]}"#
        transport.replies = [.http(200, Data(bad.utf8))]
        let result = await engine.syncAll(force: true)
        XCTAssertEqual(result.healthError, .invalidResponse)
        let day = try store.healthDay(on: now)
        XCTAssertEqual(day.pending, 1)
        XCTAssertEqual(day.products.count, 2)
    }

    func testTimeCorrectionMovesRecordAcrossLocalMidnightWithoutMutatingSource() async throws {
        let at = try XCTUnwrap(ExtrasCodec.parseWireDate("2026-12-17T22:59:59Z"))
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Europe/Copenhagen")!
        var note = HealthEntry(type: .note, at: at)
        note.data.text = "Night"
        try store.saveHealth(note)
        transport.replies = [reply(#"[{"id":"\#(note.id)","fix":{"at":"2026-12-17T23:00:00Z"}}]"#)]
        _ = await engine.syncAll(force: true)
        XCTAssertTrue(try store.healthDay(on: at, calendar: cal).entries.isEmpty)
        let next = try store.healthDay(on: at.addingTimeInterval(1), calendar: cal)
        XCTAssertEqual(next.entries.first?.source.data.at, at)
        XCTAssertEqual(next.entries.first?.value.at, at.addingTimeInterval(1))
    }

    func testSaveDuringRestoreAbortsReplacement() async throws {
        transport.handler = { [unowned self] _ in
            var note = HealthEntry(type: .note, at: self.now)
            note.data.text = "New phone"
            do { try self.store.saveHealth(note) } catch { XCTFail("\(error)") }
            return .http(200, FakeServer().snapshot)
        }
        do {
            try await engine.restore(force: false)
            XCTFail("Restore ignored a concurrent change")
        } catch SyncError.localChanges {}
        XCTAssertEqual(try store.dirtyHealth().first?.data.text, "New phone")
    }
}

extension HealthLogTests {
    func testConflictRequiresReviewAndANewLocalEditToAdvanceBeyondSoma() async throws {
        var note = HealthEntry(type: .note, at: now)
        note.data.text = "First"
        let saved = try store.saveHealth(note)
        let stale = #"{"detail":{"id":"\#(note.id)","version":8,"message":"Stale or divergent health entry"}}"#
        transport.replies = [.http(409, Data(stale.utf8)), reply()]
        _ = await engine.syncAll(force: true)
        XCTAssertEqual(try store.dirtyHealth().first?.data.version, 1)
        let conflict = try XCTUnwrap(store.healthDay(on: now).entries.first)
        XCTAssertEqual(conflict.rejectedVersion, 8)
        XCTAssertEqual(try store.healthDay(on: now).reviewDate, now)
        var edited = saved
        edited.data.text = "Updated after review"
        XCTAssertThrowsError(try store.saveHealth(edited))
        let replacement = try store.saveHealth(edited, replacingVersion: conflict.rejectedVersion)
        XCTAssertEqual(replacement.data.version, 9)
        _ = await engine.syncAll(force: true)
        XCTAssertTrue(try store.dirtyHealth().isEmpty)
    }
}

extension HealthLogTests {
    func testKnownStaleVersionIsHeldForReviewWhileFreshRowsSync() async throws {
        var note = HealthEntry(type: .note, at: now)
        note.data.text = "Earlier draft"
        try store.saveHealth(note)
        let stale = #"{"detail":{"id":"\#(note.id)","version":8,"message":"Stale or divergent health entry"}}"#
        transport.replies = [.http(409, Data(stale.utf8)), reply()]
        _ = await engine.syncAll(force: true)
        var newNote = HealthEntry(type: .note, at: now)
        newNote.data.text = "Later draft"
        try store.saveHealth(newNote)
        _ = await engine.syncAll(force: true)
        let sent = try XCTUnwrap(transport.requests.last?.httpBody)
        XCTAssertFalse(String(decoding: sent, as: UTF8.self).contains(note.id))
        XCTAssertEqual(try store.dirtyHealth().map(\.id), [note.id])
    }
}

extension HealthLogTests {
    func testInvalidCorrectionForYetUnrestoredRecordCannotAcknowledgeUploads() async throws {
        var note = HealthEntry(type: .note, at: now)
        note.data.text = "Pending"
        try store.saveHealth(note)
        transport.replies = [reply(#"[{"id":"01020304-0000-4040-8888-000000000003","fix":{"status":"uncertain"}}]"#)]
        let result = await engine.syncAll(force: true)
        XCTAssertEqual(result.healthError, .invalidResponse)
        XCTAssertEqual(try store.dirtyHealth().count, 1)
    }
}

extension HealthLogTests {
    func testBlankSkippedAmountWithCachedTakenOverrideNeedsReview() throws {
        let product = try JSONDecoder().decode([HealthProduct].self, from: Data(products.utf8))[0]
        var dose = HealthEntry(product: product, slot: "AM", at: now, status: .skipped)
        dose.data.amount = ""
        let entry = try store.saveHealth(dose)
        let fix = HealthCorrection(id: entry.id, fix: ["status": .string("taken")])
        try store.acceptHealth(HealthReply(products: [product], corrections: [fix]), sent: [])
        XCTAssertEqual(try store.healthDay(on: now).entries.first?.conflict, true)
    }
}

extension HealthLogTests {
    func testUnrelatedFoodFailureStillSendsDoseChanges() async throws {
        try store.save(FoodEntry.new(at: now, meal: .lunch, method: .quick_add))
        var weight = HealthEntry(type: .weight, at: now)
        weight.data.kg = 65
        try store.saveHealth(weight)
        transport.replies = [.http(500, Data()), reply()]
        let report = await engine.syncAll(force: true)
        XCTAssertEqual(report.error, .http(500))
        XCTAssertEqual(report.healthSent, 1)
        XCTAssertTrue(try store.dirtyHealth().isEmpty)
    }

    func testValidationErrorLeavesOneBadEntryPending() async throws {
        for kg in [65.0, 67.0] {
            var weight = HealthEntry(type: .weight, at: now)
            weight.data.kg = kg
            try store.saveHealth(weight)
        }
        transport.replies = [.http(422, Data()), .http(422, Data()), reply()]
        let report = await engine.syncAll(force: true)
        XCTAssertNotNil(report.healthError)
        XCTAssertEqual(report.healthSent, 1)
        XCTAssertEqual(try store.dirtyHealth().count, 1)
    }
}

extension HealthLogTests {
    func testQuarantinedMealsBlockReplacement() throws {
        let snapshot = RestoreSnapshot(foods: [], meals: [], targets: [], entries: [])
        try store.quarantine(kind: .hr_minute, id: "hr", error: "Bad sample", payload: "{}")
        XCTAssertFalse(try store.hasUnsyncedChanges())
        try store.quarantine(kind: .food_entries, id: "meal", error: "Rejected", payload: "{}")
        XCTAssertThrowsError(try store.replaceAll(fromRestore: snapshot, force: false))
    }
}
