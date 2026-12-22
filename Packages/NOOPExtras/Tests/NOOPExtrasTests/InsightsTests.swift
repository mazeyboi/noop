import XCTest
@testable import NOOPExtras

final class InsightsTests: XCTestCase {
    var store: ExtrasStore!

    override func setUpWithError() throws { store = try ExtrasStore(db: ExtrasDatabase.inMemory()) }

    func reply(_ extra: String) throws -> HealthReply {
        let json = #"{"products":[],"corrections":[],"features":["insights"]\#(extra)}"#
        return try ExtrasCodec.wireDecoder.decode(HealthReply.self, from: Data(json.utf8))
    }

    func row(_ day: String, _ kcal: Int, complete: Bool = true) -> String {
        #"{"day":"\#(day)","kcal":\#(kcal),"protein":120.5,"carbs":200,"fat":60,"complete":\#(complete)}"#
    }

    func test_intake_is_cached_in_day_order_and_bad_rows_are_skipped() throws {
        let rows = [row("2026-12-02", 2000), "{\"day\":\"x\",\"kcal\":1}", row("2026-12-01", 1900), row("2026-12-01", 5), row("2026-12-03", -4)]
        try store.acceptHealth(reply(#","intake":[\#(rows.joined(separator: ","))]"#), sent: [])
        XCTAssertEqual(try store.intake().map(\.day), ["2026-12-01", "2026-12-02"])
        XCTAssertEqual(try store.intake().first?.kcal, 1900)
    }

    func test_intake_missing_keeps_empty_clears_and_non_list_is_ignored() throws {
        try store.acceptHealth(reply(#","intake":[\#(row("2026-12-01", 1900))]"#), sent: [])
        try store.acceptHealth(reply(""), sent: [])
        try store.acceptHealth(reply(#","intake":"oops""#), sent: [])
        XCTAssertEqual(try store.intake().count, 1)
        try store.acceptHealth(reply(#","intake":[]"#), sent: [])
        XCTAssertEqual(try store.intake().count, 0)
    }

    func test_expenditure_missing_keeps_null_clears_garbage_is_ignored() throws {
        try store.acceptHealth(reply(#","expenditure":{"kcal":2140,"days":21,"confidence":"ok"}"#), sent: [])
        XCTAssertEqual(try store.expenditure(), Expenditure(kcal: 2140, days: 21, confidence: .ok))
        try store.acceptHealth(reply(""), sent: [])
        XCTAssertNotNil(try store.expenditure())
        try store.acceptHealth(reply(#","expenditure":{"kcal":"x"}"#), sent: [])
        XCTAssertNotNil(try store.expenditure())
        try store.acceptHealth(reply(#","expenditure":{"kcal":50,"days":21,"confidence":"ok"}"#), sent: [])   // implausible
        XCTAssertNotNil(try store.expenditure())
        try store.acceptHealth(reply(#","expenditure":null"#), sent: [])
        XCTAssertNil(try store.expenditure())
    }

    func test_week_summary_averages_complete_days_in_the_last_seven() {
        func d(_ day: String, _ kcal: Double, _ p: Double, complete: Bool = true) -> IntakeDay {
            IntakeDay(day: day, kcal: kcal, protein: p, carbs: 0, fat: 0, complete: complete)
        }
        let days = [d("2026-11-20", 3000, 300), d("2026-12-01", 2000, 100), d("2026-12-02", 1800, 120), d("2026-12-04", 2200, 110),
                    d("2026-12-06", 2000, 130), d("2026-12-07", 900, 50, complete: false)]
        let s = IntakeSummary(days: days)
        XCTAssertEqual(s?.days, 4)                               // 11-20 is outside the week, today is incomplete
        XCTAssertEqual(s?.avgKcal, 2000)
        XCTAssertEqual(s?.avgProtein, 115)
        XCTAssertNil(IntakeSummary(days: Array(days[1...2])))   // fewer than 3 days
    }
}
