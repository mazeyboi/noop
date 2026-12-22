import XCTest
@testable import NOOPExtras

final class ReminderTests: XCTestCase {
    private var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    private func at(_ h: Int, _ m: Int = 0, day: Int = 0) -> Date {
        cal.date(byAdding: .day, value: day, to: cal.date(from: DateComponents(year: 2026, month: 12, day: 19, hour: h, minute: m))!)!
    }
    private func plan(now: Date, times: [String: Int]) throws -> [Reminder] {
        let store = try ExtrasStore(db: ExtrasDatabase.inMemory(), now: { now })
        try store.seedDemo(now: now, calendar: cal)                 // Vitamin D (morning) already taken today
        return ReminderPlan.schedule(now: now, today: try store.healthDay(on: now, calendar: cal),
                                     settings: ReminderSettings(medicine: times, supplement: times), calendar: cal)
    }

    func test_today_names_only_what_is_still_open_and_later_days_name_the_whole_slot() throws {
        let r = try plan(now: at(7), times: ["morning": 8 * 60, "evening": 21 * 60 + 30])
        XCTAssertEqual(r.count, 41)                                    // medicine 14 mornings; supplements 13 mornings and 14 evenings
        XCTAssertEqual(r[0].fireAt, at(8))
        XCTAssertEqual(r[0].names, ["Elvanse"])
        XCTAssertEqual(r[1].fireAt, at(21, 30))
        XCTAssertEqual(r[1].names, ["Magnesium"])
        XCTAssertEqual(r[2].fireAt, at(8, day: 1))
        XCTAssertEqual(r[2].names, ["Elvanse"])                        // medicine and supplements never share a notification
        XCTAssertEqual(r[2].kind, .medicine)
        XCTAssertEqual(r[3].fireAt, at(8, day: 1))
        XCTAssertEqual(r[3].names, ["Vitamin D"])
        XCTAssertEqual(r[3].kind, .supplement)
        XCTAssertEqual(Set(r.map(\.id)).count, r.count)
    }

    func test_nothing_for_a_passed_time_a_slot_without_a_time_or_as_needed() throws {
        let r = try plan(now: at(9), times: ["morning": 8 * 60])
        XCTAssertEqual(r.filter { $0.kind == .medicine }.map(\.fireAt), (1...13).map { at(8, day: $0) })
        XCTAssertFalse(r.contains { $0.names.contains("Sumatriptan") })
    }

    func test_a_time_for_medicine_says_nothing_about_supplements() throws {
        let now = at(7)
        let store = try ExtrasStore(db: ExtrasDatabase.inMemory(), now: { now })
        try store.seedDemo(now: now, calendar: cal)
        let r = ReminderPlan.schedule(now: now, today: try store.healthDay(on: now, calendar: cal),
                                      settings: ReminderSettings(medicine: ["morning": 480, "evening": 1_200]), calendar: cal)
        XCTAssertEqual(Set(r.map(\.kind)), [.medicine])
    }

    func test_times_saved_before_the_split_cover_both() throws {
        let old = try JSONDecoder().decode(ReminderSettings.self, from: Data(#"{"times":{"morning":480}}"#.utf8))
        XCTAssertEqual(old, ReminderSettings(medicine: ["morning": 480], supplement: ["morning": 480]))
        var new = old
        new[.supplement] = [:]
        XCTAssertEqual(try JSONDecoder().decode(ReminderSettings.self, from: JSONEncoder().encode(new)), ReminderSettings(medicine: ["morning": 480]))
    }

    func test_a_slot_done_today_is_not_reminded_today() throws {
        let now = at(7)
        let store = try ExtrasStore(db: ExtrasDatabase.inMemory(), now: { now })
        try store.seedDemo(now: now, calendar: cal)
        let elvanse = try store.healthDay(on: now, calendar: cal).products.first { $0.name == "Elvanse" }!
        try store.saveHealth(HealthEntry(product: elvanse, slot: "morning", at: now, status: .skipped))
        let r = ReminderPlan.schedule(now: now, today: try store.healthDay(on: now, calendar: cal),
                                      settings: ReminderSettings(medicine: ["morning": 8 * 60]), calendar: cal)
        XCTAssertEqual(r.first?.fireAt, at(8, day: 1))
    }
}
