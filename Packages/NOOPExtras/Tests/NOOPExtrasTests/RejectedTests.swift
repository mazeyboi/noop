import XCTest
@testable import NOOPExtras

final class RejectedTests: XCTestCase {
    func reply(_ rejected: String) throws -> HealthReply {
        try ExtrasCodec.wireDecoder.decode(HealthReply.self, from: Data(#"{"products":[],"corrections":[]\#(rejected)}"#.utf8))
    }

    func test_health_batch_asks_for_rejected() throws {
        let body = try ExtrasCodec.wireEncoder.encode(SyncAPI.HealthBatch(records: []))
        XCTAssertEqual(String(decoding: body, as: UTF8.self).contains(#""accepts_rejected":true"#), true)
    }

    func test_fixture_and_old_soma() throws {
        let r = try ExtrasCodec.wireDecoder.decode(HealthReply.self, from: fixture("sync_reply.json"))
        XCTAssertEqual(r.rejected, [RejectedRecord(id: "aaaaaaaa-0000-4000-8000-000000000002", reason: "Check the amount and status in Soma.")])
        XCTAssertEqual(try reply("").rejected, [])
        XCTAssertEqual(try reply(#","rejected":"oops""#).rejected, [])
    }

    func test_refused_entry_is_not_retried_and_is_listed_until_decided() throws {
        let store = try ExtrasStore(db: ExtrasDatabase.inMemory())
        var note = HealthEntry(type: .note, at: Date())
        note.data.text = "Walk"
        let saved = try store.saveHealth(note)
        let other = try store.saveHealth(HealthEntry(type: .note, at: Date()).withText("Fine"))
        try store.acceptHealth(try reply(#","rejected":[{"id":"\#(saved.id)","reason":"Stale."}]"#), sent: [saved, other])
        XCTAssertTrue(try store.dirtyHealth().isEmpty)
        XCTAssertFalse(try store.hasUnsyncedChanges())
        let refused = try store.refusedHealth()
        XCTAssertEqual(refused.map(\.entry.id), [saved.id])
        XCTAssertEqual(refused.first?.reason, "Stale.")
        try store.keepRefused(saved.id)
        XCTAssertTrue(try store.refusedHealth().isEmpty)
        XCTAssertNotNil(try store.healthDay(on: Date()).entries.first { $0.id == saved.id })
    }

    func test_delete_removes_it_and_an_edit_sends_again() throws {
        let store = try ExtrasStore(db: ExtrasDatabase.inMemory())
        let a = try store.saveHealth(HealthEntry(type: .note, at: Date()).withText("A"))
        let b = try store.saveHealth(HealthEntry(type: .note, at: Date()).withText("B"))
        try store.acceptHealth(try reply(#","rejected":[{"id":"\#(a.id)","reason":"x."},{"id":"\#(b.id)","reason":"y."}]"#), sent: [a, b])
        try store.deleteRefused(a.id)
        XCTAssertNil(try store.healthDay(on: Date()).entries.first { $0.id == a.id })
        var edited = b
        edited.data.text = "B2"
        try store.saveHealth(edited)
        XCTAssertEqual(try store.dirtyHealth().map(\.id), [b.id])
        XCTAssertTrue(try store.refusedHealth().isEmpty)
    }
}

private extension HealthEntry {
    func withText(_ t: String) -> HealthEntry { var e = self; e.data.text = t; return e }
}
