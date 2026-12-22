import Foundation
import XCTest
@testable import NOOPExtras

final class WebDoseTests: XCTestCase {
    let now = ExtrasCodec.parseWireDate("2026-12-19T07:00:00Z")!
    let productID = "01020304-0000-4040-8888-000000000001"
    let doseID = "01020304-0000-4040-8888-000000000002"
    var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(secondsFromGMT: 0)!
        return c
    }

    func snapshot(slots: String = #"["morning"]"#, doses: String? = nil, asNeeded: Bool = false) -> String {
        let products = #"[{"id":"\#(productID)","name":"Sample A","kind":"medicine","amount":"2 units","as_needed":\#(asNeeded),"slots":\#(slots)}]"#
        return #"{"products":\#(products),"corrections":[]"# + (doses.map { #","web_doses":\#($0)"# } ?? "") + "}"
    }

    func dose(id: String? = nil, slot: String? = nil, at: String = "2026-12-19T06:00:00Z") -> String {
        #"{"id":"\#(id ?? doseID)","product_id":"\#(productID)","name":"Sample A","kind":"medicine","amount":"1 unit","at":"\#(at)""#
            + (slot.map { #","slot":"\#($0)""# } ?? "") + "}"
    }

    func receive(_ json: String, in store: ExtrasStore) throws {
        let reply = try ExtrasCodec.wireDecoder.decode(HealthReply.self, from: Data(json.utf8))
        try store.acceptHealth(reply, sent: [])
    }

    func testSingleWebRecordClosesOneSlotWithoutCreatingPhoneRecord() throws {
        let store = try ExtrasStore(db: ExtrasDatabase.inMemory())
        try receive(snapshot(doses: "[\(dose(slot: "morning"))]"), in: store)
        let day = try store.healthDay(on: now, calendar: calendar)
        XCTAssertEqual(day.planned(.medicine).done, 1)
        XCTAssertEqual(DoseShortcut.decide(productID: productID, day: day, now: now, calendar: calendar),
                       .alreadyDone(ExtrasCodec.parseWireDate("2026-12-19T06:00:00Z")))
        let settings = ReminderSettings(medicine: ["morning": 480], supplement: ["morning": 480])
        XCTAssertEqual(ReminderPlan.schedule(now: now, today: day, settings: settings, calendar: calendar, days: 1), [])
        XCTAssertTrue(day.entries.isEmpty)
        XCTAssertTrue(try store.dirtyHealth().isEmpty)
    }

    func testKnownWebSlotLeavesSecondSlotOpen() throws {
        let store = try ExtrasStore(db: ExtrasDatabase.inMemory())
        try receive(snapshot(slots: #"["morning","evening"]"#, doses: "[\(dose(slot: "morning"))]"), in: store)
        let day = try store.healthDay(on: now, calendar: calendar)
        XCTAssertEqual(day.planned(.medicine).done, 1)
        let settings = ReminderSettings(medicine: ["morning": 480, "evening": 1_200], supplement: ["morning": 480, "evening": 1_200])
        XCTAssertEqual(ReminderPlan.schedule(now: now, today: day, settings: settings, calendar: calendar, days: 1)
            .map(\.slot), ["evening"])
        XCTAssertThrowsError(try store.saveDose(productID: productID, slot: "morning", at: now,
                                                status: .skipped, calendar: calendar))
        try store.saveDose(productID: productID, slot: "evening", at: now, status: .taken, calendar: calendar)
        XCTAssertEqual(try store.healthDay(on: now, calendar: calendar).planned(.medicine).done, 2)
    }

    func testUnknownMultiSlotDoseRequiresCurrentExplicitReview() throws {
        let store = try ExtrasStore(db: ExtrasDatabase.inMemory())
        let slots = #"["morning","evening"]"#
        try receive(snapshot(slots: slots, doses: "[\(dose())]"), in: store)
        let day = try store.healthDay(on: now, calendar: calendar)
        XCTAssertEqual(day.planned(.medicine).done, 0)
        let review = day.webDoseReview(productID: productID, slot: "morning")
        XCTAssertEqual(review.map(\.id), [doseID])
        XCTAssertEqual(DoseShortcut.decide(productID: productID, day: day, now: now, calendar: calendar), .review)
        let settings = ReminderSettings(medicine: ["morning": 480, "evening": 1_200], supplement: ["morning": 480, "evening": 1_200])
        XCTAssertTrue(ReminderPlan.schedule(now: now, today: day, settings: settings, calendar: calendar, days: 1).isEmpty)
        XCTAssertThrowsError(try store.saveDose(productID: productID, slot: "morning", at: now,
                                                status: .taken, calendar: calendar))

        try receive(snapshot(slots: slots, doses: "[\(dose(at: "2026-12-19T05:30:00Z"))]"), in: store)
        XCTAssertThrowsError(try store.saveDose(productID: productID, slot: "morning", at: now, status: .taken,
                                                confirmedWebDoses: review, calendar: calendar))
        let updated = try store.healthDay(on: now, calendar: calendar).webDoses
        let phone = try store.saveDose(productID: productID, slot: "morning", at: now, status: .taken,
                                       confirmedWebDoses: updated, calendar: calendar)
        XCTAssertThrowsError(try store.saveDose(productID: productID, slot: "morning", at: now, status: .taken,
                                                confirmedWebDoses: updated, calendar: calendar))
        XCTAssertEqual(try store.healthDay(on: now, calendar: calendar).entries.map(\.id), [phone.id])
        XCTAssertEqual(try store.healthDay(on: now, calendar: calendar).webDoses, updated)
        XCTAssertEqual(try store.dirtyHealth().map(\.id), [phone.id])
    }

    func testUnknownSlotWithOnePlannedSlotMayBeAnExtraDose() throws {
        let store = try ExtrasStore(db: ExtrasDatabase.inMemory())
        try receive(snapshot(doses: "[\(dose())]"), in: store)
        let day = try store.healthDay(on: now, calendar: calendar)
        XCTAssertEqual(day.planned(.medicine).done, 0)
        XCTAssertEqual(DoseShortcut.decide(productID: productID, day: day, now: now, calendar: calendar), .review)
        XCTAssertThrowsError(try store.saveDose(productID: productID, slot: "morning", at: now,
                                                status: .skipped, calendar: calendar))
        try store.saveDose(productID: productID, slot: "morning", at: now, status: .taken,
                           confirmedWebDoses: day.webDoses, calendar: calendar)
        XCTAssertEqual(try store.healthDay(on: now, calendar: calendar).planned(.medicine).done, 1)
    }

    func testDuplicateWebRecordsAndAsNeededStayUnassigned() throws {
        let store = try ExtrasStore(db: ExtrasDatabase.inMemory())
        let second = "01020304-0000-4040-8888-000000000003"
        let records = "[\(dose()),\(dose(id: second))]"
        for isAsNeeded in [false, true] {
            try receive(snapshot(doses: records, asNeeded: isAsNeeded), in: store)
            let day = try store.healthDay(on: now, calendar: calendar)
            XCTAssertEqual(day.webDoses.map(\.id), [doseID, second])
            XCTAssertEqual(day.planned(.medicine).done, 0)
            XCTAssertEqual(DoseShortcut.decide(productID: productID, day: day, now: now, calendar: calendar), .review)
            XCTAssertThrowsError(try store.saveDose(productID: productID, slot: isAsNeeded ? nil : "morning",
                                                    at: now, status: .taken, calendar: calendar))
        }
    }

    func testCacheReopensAndDistinguishesOldServerFromEmptySnapshot() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("web-doses.sqlite")
        do {
            let store = ExtrasStore(db: try ExtrasDatabase.open(at: url))
            let reply = snapshot(doses: "[\(dose())]")
            try receive(reply, in: store)
            try receive(reply, in: store)
        }
        let store = ExtrasStore(db: try ExtrasDatabase.open(at: url))
        XCTAssertEqual(try store.healthDay(on: now, calendar: calendar).webDoses.map(\.id), [doseID])
        try receive(snapshot(), in: store)
        XCTAssertEqual(try store.healthDay(on: now, calendar: calendar).webDoses.map(\.id), [doseID])
        XCTAssertTrue(try store.healthDay(on: now.addingTimeInterval(86_400), calendar: calendar).webDoses.isEmpty)
        XCTAssertThrowsError(try receive(snapshot(doses: "[\(dose()),\(dose())]"), in: store))
        XCTAssertEqual(try store.healthDay(on: now, calendar: calendar).webDoses.map(\.id), [doseID])
        try receive(snapshot(doses: "[]"), in: store)
        XCTAssertTrue(try store.healthDay(on: now, calendar: calendar).webDoses.isEmpty)
    }

    func testRepeatedHTTPHealthSyncNeverUploadsWebDose() async throws {
        let store = try ExtrasStore(db: ExtrasDatabase.inMemory())
        let json = Data(snapshot(doses: "[\(dose())]").utf8)
        let transport = FakeTransport([.http(200, json), .http(200, json)])
        let config = SyncConfig(baseURL: URL(string: "https://example.test/api/v1")!, token: "fixture")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let engine = try SyncEngine(store: store, api: SyncAPI(config: config, transport: transport),
                                    photos: PhotoStore(directory: directory, store: store))
        let first = await engine.syncAll(force: true)
        let second = await engine.syncAll(force: true)
        XCTAssertNil(first.healthError)
        XCTAssertNil(second.healthError)
        XCTAssertEqual(transport.requests.map { $0.url?.path }, ["/api/v1/health/sync", "/api/v1/health/sync"])
        for index in transport.requests.indices {
            XCTAssertEqual((transport.body(index)["records"] as? [Any])?.count, 0)
        }
        XCTAssertEqual(try store.healthDay(on: now, calendar: calendar).webDoses.map(\.id), [doseID])
    }

    func testRestoreLoadsWebDoseWithoutAddingPhoneHistory() throws {
        let store = try ExtrasStore(db: ExtrasDatabase.inMemory())
        let suffix = #","health_entries":[],"foods":[],"meals":[],"targets":[],"food_entries":[],"photos":[]}"#
        let json = String(snapshot(doses: "[\(dose())]").dropLast()) + suffix
        let restored = try ExtrasCodec.wireDecoder.decode(RestoreSnapshot.self, from: Data(json.utf8))
        try store.replaceAll(fromRestore: restored)
        let day = try store.healthDay(on: now, calendar: calendar)
        XCTAssertEqual(day.webDoses.map(\.id), [doseID])
        XCTAssertTrue(day.entries.isEmpty)
        XCTAssertTrue(try store.dirtyHealth().isEmpty)
    }
}
