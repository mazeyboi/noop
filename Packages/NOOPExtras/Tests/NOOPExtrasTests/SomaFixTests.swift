import Foundation
import GRDB
import XCTest
@testable import NOOPExtras

/// Soma's `food_corrections` are shown over the phone's meals, never written into them.
extension HealthLogTests {
    func foodEntry(kcal: Double, status: EntryStatus = .logged) throws -> FoodEntry {
        let e = FoodEntry.new(at: now, meal: .lunch, method: .quick_add, status: status, items: [
            EntryItem(name: "Soup", grams: 300, nutrients: Nutrients(kcal: kcal, proteinG: 10, carbsG: 20, fatG: 5, caffeineMg: 40)),
        ])
        try store.save(e)
        return e
    }

    func accept(_ foodCorrections: String) throws {
        let json = #"{"products":[],"corrections":[],"food_corrections":\#(foodCorrections)}"#
        try store.acceptHealth(ExtrasCodec.wireDecoder.decode(HealthReply.self, from: Data(json.utf8)), sent: [])
    }

    func testFoodCorrectionsDecodeLenientlyAndOldServerDecodesEmpty() throws {
        let old = try ExtrasCodec.wireDecoder.decode(HealthReply.self, from: Data(#"{"products":[],"corrections":[]}"#.utf8))
        XCTAssertEqual(old.foodCorrections, [])
        let json = #"""
        {"products":[],"corrections":[],"food_corrections":[
          {"kind":"food_entries","id":"a","fix":{"kcal":500,"proteinG":30,"hidden":false,"mood":"x","fatG":"bad"}},
          {"kind":"noop_intake","id":"caffeine|1","fix":{"mg":80,"ml":"x"}},
          {"kind":"workouts","id":"w","fix":{"kcal":1}}]}
        """#
        let reply = try ExtrasCodec.wireDecoder.decode(HealthReply.self, from: Data(json.utf8))
        XCTAssertEqual(reply.foodCorrections.map(\.usableFix), [
            ["kcal": .number(500), "proteinG": .number(30), "hidden": .bool(false)], ["mg": .number(80)], [:],
        ])
    }

    func testFixedKcalAndHiddenMealOverlayWithoutTouchingTheRecord() throws {
        let fixed = try foodEntry(kcal: 300), hidden = try foodEntry(kcal: 200), plain = try foodEntry(kcal: 100)
        try store.markSynced(kind: .food_entries, records: store.dirty(kind: .food_entries))
        try accept(#"""
        [{"kind":"food_entries","id":"\#(fixed.id)","fix":{"kcal":450,"proteinG":25,"unknown":1}},
         {"kind":"food_entries","id":"\#(hidden.id)","fix":{"hidden":true}}]
        """#)

        let shown = try store.entries(on: now)
        XCTAssertEqual(shown.map(\.id), [fixed.id, plain.id])
        let first = try XCTUnwrap(shown.first)
        XCTAssertEqual(first.shownTotals.kcal, 450)
        XCTAssertEqual(first.shownTotals.proteinG, 25)
        XCTAssertEqual(first.shownTotals.carbsG, 20)
        XCTAssertEqual(first.totals.kcal, 300)
        XCTAssertEqual(try store.dayTotals(on: now).logged.kcal, 550)
        XCTAssertEqual(try store.entry(id: fixed.id)?.totals.kcal, 300)
        XCTAssertEqual(try store.entry(id: hidden.id)?.totals.kcal, 200)

        // The phone's own later edit wins until Soma answers again.
        var edit = try XCTUnwrap(store.entry(id: fixed.id))
        edit.items[0].nutrients.kcal = 320
        try store.save(edit)
        XCTAssertEqual(try store.entries(on: now).first?.shownTotals.kcal, 320)
    }

    func testUndoneCorrectionAndOldServerReplyDisappear() throws {
        let fixed = try foodEntry(kcal: 300), hidden = try foodEntry(kcal: 200)
        try store.markSynced(kind: .food_entries, records: store.dirty(kind: .food_entries))
        try accept(#"[{"kind":"food_entries","id":"\#(fixed.id)","fix":{"kcal":450}},{"kind":"food_entries","id":"\#(hidden.id)","fix":{"hidden":true}}]"#)
        XCTAssertEqual(try store.dayTotals(on: now).logged.kcal, 450)
        try accept("[]")                                   // Soma undid both
        XCTAssertEqual(try store.entries(on: now).count, 2)
        XCTAssertEqual(try store.dayTotals(on: now).logged.kcal, 500)
        try accept(#"[{"kind":"food_entries","id":"\#(fixed.id)","fix":{"kcal":450}}]"#)
        try store.acceptHealth(HealthReply(products: [], corrections: []), sent: [])   // an old server omits the key
        XCTAssertEqual(try store.dayTotals(on: now).logged.kcal, 500)
        XCTAssertNil(try store.foodFix(kind: "food_entries", id: fixed.id))
    }

    func testPendingPhotoDraftIsUntouched() throws {
        let logged = try foodEntry(kcal: 300)
        let draft = try foodEntry(kcal: 0, status: .pending)
        try store.markSynced(kind: .food_entries, records: store.dirty(kind: .food_entries))
        try accept(#"[{"kind":"food_entries","id":"\#(logged.id)","fix":{"kcal":450}},{"kind":"food_entries","id":"\#(draft.id)","fix":{"kcal":999}}]"#)
        let totals = try store.dayTotals(on: now)
        XCTAssertEqual(totals.logged.kcal, 450 + 999)      // Soma has kcal for the draft: it counts, like in Soma
        XCTAssertEqual(totals.pendingCount, 0)
        XCTAssertEqual(try store.entry(id: draft.id), draft.withUpdatedAt(try XCTUnwrap(store.entry(id: draft.id)).updatedAt))
    }

    func testEditingOrDeletingACorrectedFoodEntryReplacesTheFix() throws {
        let fixed = try foodEntry(kcal: 300), plain = try foodEntry(kcal: 100)
        let flag = { (id: String) in try self.store.dirty(kind: .food_entries).first { $0.id == id }?.data["replaces_fix"] }
        XCTAssertNil(try flag(fixed.id))                    // nothing to replace yet: wire format unchanged
        try store.markSynced(kind: .food_entries, records: store.dirty(kind: .food_entries))
        try accept(#"[{"kind":"food_entries","id":"\#(fixed.id)","fix":{"kcal":450}}]"#)

        var edit = try XCTUnwrap(store.entries(on: now).first { $0.id == fixed.id })
        edit.items[0].nutrients.kcal = 400
        try store.save(edit)
        XCTAssertEqual(try flag(fixed.id), .bool(true))
        try store.deleteEntry(id: plain.id)
        XCTAssertNil(try flag(plain.id))
    }

    func testAnAutomaticUpdateNeverReplacesALaterCorrection() throws {
        let e = try foodEntry(kcal: 300)
        let flag = { try self.store.dirty(kind: .food_entries).first { $0.id == e.id }?.data["replaces_fix"] }
        try accept(#"[{"kind":"food_entries","id":"\#(e.id)","fix":{"kcal":450}}]"#)
        try store.save(XCTUnwrap(store.entry(id: e.id)))   // deliberate edit: replaces Soma's 450
        XCTAssertEqual(try flag(), .bool(true))
        try store.markSynced(kind: .food_entries, records: store.dirty(kind: .food_entries))
        try accept(#"[{"kind":"food_entries","id":"\#(e.id)","fix":{"kcal":500}}]"#)
        _ = try store.updateEntry(id: e.id) { $0.note = "estimate arrived"; return true }
        XCTAssertNil(try flag())                            // the estimate is not a deliberate edit
    }

    func testThePhonesOwnDatabaseUpgradesAndKeepsFood() throws {
        let url = directory.appendingPathComponent("phone-v4.sqlite")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        do {
            let db = try DatabaseQueue(path: url.path)
            try ExtrasDatabase.migrator.migrate(db, upTo: "v4-food-fixes")
            // what an older app wrote (a save today also reads foodFix, which that app did not have)
            let e = FoodEntry.new(id: "keep", at: now, meal: .lunch, method: .quick_add)
            try db.write { try $0.execute(sql: "INSERT INTO entry (id, json, updatedAt, deleted, dirty, at, status) VALUES (?, ?, ?, 0, 1, ?, ?)",
                arguments: [e.id, String(decoding: try ExtrasCodec.dbEncoder.encode(e), as: UTF8.self),
                            e.updatedAt.timeIntervalSince1970, e.at.timeIntervalSince1970, e.status.rawValue]) }
        }
        let reopened = try ExtrasStore(db: ExtrasDatabase.open(at: url))
        XCTAssertTrue(try reopened.db.read { try $0.tableExists("foodFix") })
        XCTAssertNotNil(try reopened.entry(id: "keep"))
    }

    func testSomaReplyFixtureIsReadInFull() throws {
        let reply = try ExtrasCodec.wireDecoder.decode(HealthReply.self, from: fixture("sync_reply.json"))
        XCTAssertEqual(reply.foodCorrections.map(\.id), ["f1"])
        XCTAssertEqual(reply.foodCorrections.first?.usableFix, ["kcal": .number(300)])
        XCTAssertEqual(reply.corrections.map(\.id), ["aaaaaaaa-0000-4000-8000-000000000001"])
        XCTAssertEqual(reply.products.count, 1)
        XCTAssertEqual(reply.webDoses?.count, 1)
        XCTAssertEqual(reply.features ?? [], ["symptom_day", "weights", "insights", "coach"])
        XCTAssertNotNil(reply.coach?.value?.targets)
        XCTAssertNotNil(reply.weights)
        XCTAssertNotNil(reply.intake)
        XCTAssertNotNil(reply.expenditure)
    }
}

private extension FoodEntry {
    func withUpdatedAt(_ d: Date) -> FoodEntry { var e = self; e.updatedAt = d; return e }
}

extension HealthLogTests {
    func testFailedMealWithSomaKcalCountsInTheDayButWithoutKcalDoesNot() throws {
        let withKcal = try foodEntry(kcal: 0, status: .failed), without = try foodEntry(kcal: 0, status: .failed)
        try store.markSynced(kind: .food_entries, records: store.dirty(kind: .food_entries))
        try accept(#"""
        [{"kind":"food_entries","id":"\#(withKcal.id)","fix":{"kcal":420}},
         {"kind":"food_entries","id":"\#(without.id)","fix":{"proteinG":9}}]
        """#)
        let t = try store.dayTotals(on: now)
        XCTAssertEqual(t.logged.kcal, 420)
        XCTAssertEqual(t.pendingCount, 1)
        XCTAssertTrue(try store.entries(on: now).first { $0.id == withKcal.id }!.isCounted)
    }
}

extension HealthLogTests {
    func testFoodFixTableMigratesFromV3() throws {
        let url = directory.appendingPathComponent("v3.sqlite")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        do {
            let db = try DatabaseQueue(path: url.path)
            try ExtrasDatabase.migrator.migrate(db, upTo: "v3-health-conflicts")
        }
        let reopened = try ExtrasStore(db: ExtrasDatabase.open(at: url))
        XCTAssertTrue(try reopened.db.read { try $0.tableExists("foodFix") })
    }

    func testDeletingCorrectedEntryReplacesFix() throws {
        var draft = HealthEntry(type: .weight, at: now)
        draft.data.kg = 76
        let saved = try store.saveHealth(draft)
        try store.acceptHealth(HealthReply(products: [], corrections: [HealthCorrection(id: saved.id, fix: ["kg": .number(80)])]), sent: [saved])
        let shown = try XCTUnwrap(try store.healthDay(on: now).entries.first { $0.id == saved.id })
        let removed = try store.saveHealth(shown.deletion, deleted: true)
        XCTAssertTrue(removed.deleted)
        XCTAssertEqual(removed.data.kg, 76)              // the phone's own record, not Soma's value
        XCTAssertEqual(removed.data.replacesFix, true)   // deleting on the phone is as deliberate as editing
    }

    func testEditOfCorrectedEntryStartsFromSomaValueAndReplacesFix() throws {
        var draft = HealthEntry(type: .weight, at: now)
        draft.data.kg = 76
        let corrected = try store.saveHealth(draft)
        let plainDraft = { () -> HealthEntry in var n = HealthEntry(type: .note, at: self.now); n.data.text = "Hi"; return n }()
        let plain = try store.saveHealth(plainDraft)
        let fix = HealthCorrection(id: corrected.id, fix: ["kg": .number(80)])
        try store.acceptHealth(HealthReply(products: [], corrections: [fix]), sent: [corrected, plain])

        let day = try store.healthDay(on: now)
        let shown = try XCTUnwrap(day.entries.first { $0.id == corrected.id })
        var edit = shown.editable
        XCTAssertEqual(edit.data.kg, 80)
        XCTAssertEqual(edit.data.replacesFix, true)
        edit.data.kg = 81
        let saved = try store.saveHealth(edit)
        XCTAssertEqual(saved.data.version, corrected.data.version + 1)
        XCTAssertEqual(saved.data.replacesFix, true)
        let wire = try JSONSerialization.jsonObject(with: ExtrasCodec.wireEncoder.encode(saved)) as? [String: Any]
        XCTAssertEqual((wire?["data"] as? [String: Any])?["replaces_fix"] as? Bool, true)

        var other = try XCTUnwrap(day.entries.first { $0.id == plain.id }).editable
        XCTAssertNil(other.data.replacesFix)
        other.data.text = "Hello"
        let plainSaved = try store.saveHealth(other)
        let plainWire = try JSONSerialization.jsonObject(with: ExtrasCodec.wireEncoder.encode(plainSaved)) as? [String: Any]
        XCTAssertNil((plainWire?["data"] as? [String: Any])?["replaces_fix"])
    }
}
