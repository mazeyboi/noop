import Foundation
import GRDB
import XCTest
@testable import NOOPExtras

extension HealthLogTests {
    func foodEntry(kcal: Double) throws -> FoodEntry {
        let e = FoodEntry.new(at: now, meal: .lunch, method: .quick_add, items: [
            EntryItem(name: "Soup", grams: 300, nutrients: Nutrients(kcal: kcal, proteinG: 10, carbsG: 20, fatG: 5, caffeineMg: 40)),
        ])
        try store.save(e)
        return e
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

    func testFoodCorrectionsOverlayEntriesAndTotalsWithoutTouchingTheRecord() throws {
        let fixed = try foodEntry(kcal: 300), hidden = try foodEntry(kcal: 200), plain = try foodEntry(kcal: 100)
        try store.markSynced(kind: .food_entries, records: store.dirty(kind: .food_entries))
        let json = #"""
        {"products":[],"corrections":[],"food_corrections":[
          {"kind":"food_entries","id":"\#(fixed.id)","fix":{"kcal":450,"proteinG":25,"unknown":1}},
          {"kind":"food_entries","id":"\#(hidden.id)","fix":{"hidden":true}},
          {"kind":"noop_intake","id":"caffeine|x","fix":{"mg":80}}]}
        """#
        try store.acceptHealth(ExtrasCodec.wireDecoder.decode(HealthReply.self, from: Data(json.utf8)), sent: [])

        let shown = try store.entries(on: now)
        XCTAssertEqual(shown.map(\.id), [fixed.id, plain.id])
        let first = try XCTUnwrap(shown.first)
        XCTAssertEqual(first.shownTotals.kcal, 450)
        XCTAssertEqual(first.shownTotals.proteinG, 25)
        XCTAssertEqual(first.shownTotals.carbsG, 20)
        XCTAssertEqual(first.shownTotals.caffeineMg, 40)
        XCTAssertEqual(first.totals.kcal, 300)
        XCTAssertEqual(try store.dayTotals(on: now).logged.kcal, 550)
        XCTAssertEqual(try store.entry(id: fixed.id)?.totals.kcal, 300)
        XCTAssertEqual(try store.foodFix(kind: "noop_intake", id: "caffeine|x"), ["mg": .number(80)])

        // The phone's own later edit wins until Soma answers again.
        var edit = try XCTUnwrap(store.entry(id: fixed.id))
        edit.items[0].nutrients.kcal = 320
        try store.save(edit)
        XCTAssertEqual(try store.entries(on: now).first?.shownTotals.kcal, 320)
        XCTAssertEqual(try store.dirty(kind: .food_entries).first?.data["totals"].flatMap {
            if case .object(let o) = $0 { return o["kcal"]?.doubleValue }; return nil }, 320)

        // A reply without the key (old server) clears the overlay.
        try store.markSynced(kind: .food_entries, records: store.dirty(kind: .food_entries))
        try store.acceptHealth(HealthReply(products: [], corrections: []), sent: [])
        XCTAssertEqual(try store.entries(on: now).count, 3)
        XCTAssertNil(try store.foodFix(kind: "noop_intake", id: "caffeine|x"))
    }

    func testEditingOrDeletingACorrectedFoodEntryReplacesTheFix() throws {
        let fixed = try foodEntry(kcal: 300), plain = try foodEntry(kcal: 100)
        let flag = { (id: String) in try self.store.dirty(kind: .food_entries).first { $0.id == id }?.data["replaces_fix"] }
        XCTAssertNil(try flag(fixed.id))                          // nothing to replace yet: wire format unchanged
        try store.markSynced(kind: .food_entries, records: store.dirty(kind: .food_entries))
        let json = #"{"products":[],"corrections":[],"food_corrections":[{"kind":"food_entries","id":"\#(fixed.id)","fix":{"kcal":450}}]}"#
        try store.acceptHealth(ExtrasCodec.wireDecoder.decode(HealthReply.self, from: Data(json.utf8)), sent: [])

        var edit = try XCTUnwrap(store.entries(on: now).first { $0.id == fixed.id })
        edit.items[0].nutrients.kcal = 400
        try store.save(edit)
        XCTAssertEqual(try flag(fixed.id), .bool(true))
        try store.save(XCTUnwrap(store.entry(id: fixed.id)))      // a second edit before the sync keeps it
        XCTAssertEqual(try flag(fixed.id), .bool(true))
        try store.deleteEntry(id: plain.id)
        XCTAssertNil(try flag(plain.id))

        try store.markSynced(kind: .food_entries, records: store.dirty(kind: .food_entries))
        try store.deleteEntry(id: fixed.id)
        XCTAssertEqual(try flag(fixed.id), .bool(true))           // deleting is as deliberate as editing

        try store.acceptHealth(HealthReply(products: [], corrections: []), sent: [])   // Soma cleared it
        try store.undeleteEntry(id: fixed.id)
        XCTAssertNil(try flag(fixed.id))
    }

    func testAnAutomaticUpdateNeverReplacesALaterCorrection() throws {
        let e = try foodEntry(kcal: 300)
        let flag = { try self.store.dirty(kind: .food_entries).first { $0.id == e.id }?.data["replaces_fix"] }
        let fix = { (kcal: Int) in
            let json = #"{"products":[],"corrections":[],"food_corrections":[{"kind":"food_entries","id":"\#(e.id)","fix":{"kcal":\#(kcal)}}]}"#
            try self.store.acceptHealth(ExtrasCodec.wireDecoder.decode(HealthReply.self, from: Data(json.utf8)), sent: [])
        }
        try fix(450)
        try store.save(XCTUnwrap(store.entry(id: e.id)))          // deliberate edit: replaces Soma's 450
        XCTAssertEqual(try flag(), .bool(true))
        try store.markSynced(kind: .food_entries, records: store.dirty(kind: .food_entries))
        try fix(500)                                               // Soma corrects again later
        _ = try store.updateEntry(id: e.id) { $0.note = "estimate arrived"; return true }
        XCTAssertNil(try flag())                                   // the estimate is not a deliberate edit
    }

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
