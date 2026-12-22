import XCTest
@testable import NOOPExtras

final class UnloggedTests: XCTestCase {
    /// A photo read (or not) on an earlier day must still be findable, or its meal is never counted.
    func test_unlogged_meals_from_earlier_days_are_found_and_logged_ones_are_not() throws {
        let now = Date()
        let store = try ExtrasStore(db: ExtrasDatabase.inMemory(), now: { now })
        let old = Calendar.current.date(byAdding: .day, value: -3, to: now)!
        let waiting = FoodEntry.new(at: old, meal: .dinner, method: .photo_ai, status: .pending)
        let failed = FoodEntry.new(at: old, meal: .lunch, method: .photo_ai, status: .failed)
        var gone = FoodEntry.new(at: old, meal: .snack, method: .photo_ai, status: .pending)
        gone.deleted = true
        for e in [waiting, failed, gone, FoodEntry.new(at: old, meal: .breakfast, method: .quick_add)] { try store.save(e) }
        XCTAssertEqual(Set(try store.unloggedEntries().map(\.id)), [waiting.id, failed.id])
    }
}
