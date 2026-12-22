import XCTest
@testable import NOOPExtras

final class WeightTests: XCTestCase {
    var store: ExtrasStore!

    override func setUpWithError() throws { store = try ExtrasStore(db: ExtrasDatabase.inMemory()) }

    func reply(_ weights: String?) throws -> HealthReply {
        let w = weights.map { #","weights":\#($0)"# } ?? ""
        let json = #"{"products":[],"corrections":[],"features":["weights"]\#(w)}"#
        return try ExtrasCodec.wireDecoder.decode(HealthReply.self, from: Data(json.utf8))
    }

    func test_valid_weights_are_cached_in_day_order() throws {
        try store.acceptHealth(reply(#"[{"day":"2026-12-02","kg":80.4,"trend":80.1},{"day":"2026-12-01","kg":80.0,"trend":80.0}]"#), sent: [])
        XCTAssertEqual(try store.weights().map(\.day), ["2026-12-01", "2026-12-02"])
        XCTAssertEqual(try store.weights().last?.trend, 80.1)
    }

    func test_malformed_rows_are_skipped_not_fatal() throws {
        try store.acceptHealth(reply(#"""
        [{"day":"2026-12-01","kg":80.0,"trend":80.0},{"day":"nope","kg":80,"trend":80},{"day":"2026-12-02","kg":"x","trend":80},
         {"day":"2026-12-03","kg":-4,"trend":80},{"day":"2026-12-01","kg":81,"trend":81},{"day":"2026-12-04","kg":79.0,"trend":79.5}]
        """#), sent: [])
        XCTAssertEqual(try store.weights().map(\.day), ["2026-12-01", "2026-12-04"])
        XCTAssertEqual(try store.weights().first?.kg, 80.0)                // first row of a duplicate day wins
    }

    func test_missing_key_keeps_cache_empty_list_clears_it_and_a_non_list_is_ignored() throws {
        try store.acceptHealth(reply(#"[{"day":"2026-12-01","kg":80.0,"trend":80.0}]"#), sent: [])
        try store.acceptHealth(reply(nil), sent: [])
        XCTAssertEqual(try store.weights().count, 1)
        try store.acceptHealth(reply(#""oops""#), sent: [])                // never blocks the sync
        XCTAssertEqual(try store.weights().count, 1)
        try store.acceptHealth(reply("[]"), sent: [])
        XCTAssertEqual(try store.weights().count, 0)
    }

    func test_summary_changes_use_the_trend_at_or_before_that_day() throws {
        let pts = [WeightPoint(day: "2026-11-01", kg: 82, trend: 82.0), WeightPoint(day: "2026-11-20", kg: 81, trend: 81.0),
                   WeightPoint(day: "2026-12-01", kg: 80, trend: 80.0), WeightPoint(day: "2026-12-07", kg: 79.6, trend: 79.5),
                   WeightPoint(day: "2026-12-08", kg: 79.0, trend: 79.2)]
        let s = try XCTUnwrap(WeightSummary(points: pts))
        XCTAssertEqual(s.latestTrend, 79.2)
        XCTAssertEqual(s.latestKg, 79.0)
        XCTAssertEqual(try XCTUnwrap(s.change7), -0.8, accuracy: 0.001)    // vs 2026-12-01
        XCTAssertEqual(try XCTUnwrap(s.change30), -2.8, accuracy: 0.001)   // vs 2026-11-08 -> 2026-11-01
        XCTAssertNil(WeightSummary(points: []))
    }

    func test_summary_is_nil_when_history_is_too_short() throws {
        let s = try XCTUnwrap(WeightSummary(points: [WeightPoint(day: "2026-12-08", kg: 79, trend: 79.2)]))
        XCTAssertNil(s.change7)
        XCTAssertNil(s.change30)
    }
}
