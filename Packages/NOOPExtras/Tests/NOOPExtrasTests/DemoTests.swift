import XCTest
@testable import NOOPExtras

final class DemoTests: XCTestCase {
    func test_demo_has_a_plan_one_dose_taken_and_an_old_migraine() throws {
        let now = Date()
        let store = try ExtrasStore(db: ExtrasDatabase.inMemory(), now: { now })
        try store.seedDemo(now: now)
        let today = try store.healthDay(on: now)
        XCTAssertEqual(today.products.count, 4)
        XCTAssertEqual(today.planned(.medicine).total, 1)
        XCTAssertEqual(today.planned(.medicine).done, 0)
        XCTAssertEqual(today.planned(.supplement).total, 2)
        XCTAssertEqual(today.planned(.supplement).done, 1)
        let threeDaysAgo = Calendar.current.date(byAdding: .day, value: -3, to: now)!
        XCTAssertEqual(try store.healthDay(on: threeDaysAgo).entries.map(\.value.type), [.migraine])
    }
}
