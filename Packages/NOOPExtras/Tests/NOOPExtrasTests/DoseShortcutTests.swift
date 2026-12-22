import XCTest
@testable import NOOPExtras

/// One tap on an NFC tag logs the right dose, and a second tap doesn't log it twice.
final class DoseShortcutTests: XCTestCase {
    private var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    private func at(_ h: Int) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 19, hour: h))! }

    private func day(_ now: Date, extra: Bool = false) throws -> (ExtrasStore, HealthDay) {
        let store = try ExtrasStore(db: ExtrasDatabase.inMemory(), now: { now })
        try store.seedDemo(now: now, calendar: cal)
        if extra {
            let json = #"[{"id": "0d6f1e2a-1b3c-4d5e-8f60-000000000009", "name": "Iron", "kind": "supplement", "amount": "1", "as_needed": false, "slots": ["morning", "evening"]}]"#
            let p = try ExtrasCodec.dbDecoder.decode([HealthProduct].self, from: Data(json.utf8))
            try store.db.write { try store.cacheHealth($0, HealthReply(products: p, corrections: [])) }
        }
        return (store, try store.healthDay(on: now, calendar: cal))
    }

    func test_an_open_planned_dose_is_logged_in_its_slot() throws {
        let (_, d) = try day(at(7))
        XCTAssertEqual(DoseShortcut.decide(productID: d.products.first { $0.name == "Elvanse" }!.id, day: d, now: at(7), calendar: cal), .slot("morning"))
    }

    func test_a_dose_already_logged_today_is_not_logged_again() throws {
        let (_, d) = try day(at(7))
        guard case .alreadyDone = DoseShortcut.decide(productID: d.products.first { $0.name == "Vitamin D" }!.id, day: d, now: at(7), calendar: cal)
        else { return XCTFail("Vitamin D was taken this morning") }
    }

    func test_as_needed_is_always_logged() throws {
        let (_, d) = try day(at(7))
        XCTAssertEqual(DoseShortcut.decide(productID: d.products.first { $0.name == "Sumatriptan" }!.id, day: d, now: at(7), calendar: cal), .asNeeded)
    }

    func test_with_two_open_slots_the_one_nearest_now_wins() throws {
        let (_, d) = try day(at(7), extra: true)
        let iron = d.products.first { $0.name == "Iron" }!.id
        XCTAssertEqual(DoseShortcut.decide(productID: iron, day: d, now: at(9), calendar: cal), .slot("morning"))
        XCTAssertEqual(DoseShortcut.decide(productID: iron, day: d, now: at(19), calendar: cal), .slot("evening"))
    }

    func test_a_second_tap_in_the_morning_does_not_log_the_evening_dose() throws {
        let (store, d) = try day(at(8), extra: true)
        let iron = d.products.first { $0.name == "Iron" }!
        XCTAssertEqual(DoseShortcut.decide(productID: iron.id, day: d, now: at(8), calendar: cal), .slot("morning"))
        try store.saveHealth(HealthEntry(product: iron, slot: "morning", at: at(8), status: .taken))
        let after = try store.healthDay(on: at(8), calendar: cal)
        guard case .alreadyDone = DoseShortcut.decide(productID: iron.id, day: after, now: at(8), calendar: cal)
        else { return XCTFail("the second tap logged another dose") }
    }

    func test_an_unknown_product_is_reported() throws {
        let (_, d) = try day(at(7))
        XCTAssertEqual(DoseShortcut.decide(productID: "nope", day: d, now: at(7), calendar: cal), .unknown)
    }
}
