import Foundation
import XCTest
@testable import NOOPExtras

/// Soma may start correcting a field this phone has never heard of. That must cost that one field, not the whole sync.
extension HealthLogTests {
    private func accept(_ corrections: String, sent: [HealthEntry]) throws {
        let json = #"{"products":[],"corrections":\#(corrections)}"#
        try store.acceptHealth(ExtrasCodec.wireDecoder.decode(HealthReply.self, from: Data(json.utf8)), sent: sent)
    }

    func testUnknownOrBadCorrectionFieldsAreIgnoredAndTheRestStillApplies() throws {
        var weight = HealthEntry(type: .weight, at: now)
        weight.data.kg = 76
        let saved = try store.saveHealth(weight)
        try accept(#"[{"id":"\#(saved.id)","fix":{"kg":80,"mood":"calm","severity":4,"at":"nonsense"}}]"#, sent: [saved])
        let shown = try XCTUnwrap(store.healthDay(on: now).entries.first)
        XCTAssertEqual(shown.value.kg, 80)
        XCTAssertNil(shown.value.severity)
        XCTAssertTrue(shown.corrected)
        XCTAssertTrue(try store.dirtyHealth().isEmpty)          // acknowledged: the sync went through
    }

    func testACorrectionWithNothingUsableLeavesThePhonesValue() throws {
        var weight = HealthEntry(type: .weight, at: now)
        weight.data.kg = 76
        let saved = try store.saveHealth(weight)
        try accept(#"[{"id":"\#(saved.id)","fix":{"kg":900,"mood":"calm"}},{"id":"not-an-id","fix":{"kg":70}},{"id":"\#(UUID().uuidString.lowercased())","fix":{"new":1}}]"#,
                   sent: [saved])
        let shown = try XCTUnwrap(store.healthDay(on: now).entries.first)
        XCTAssertEqual(shown.value.kg, 76)
        XCTAssertFalse(shown.corrected)
        XCTAssertTrue(try store.dirtyHealth().isEmpty)
    }
}
