import XCTest
@testable import NOOPExtras

final class DayPlanTests: XCTestCase {
    let at = Date(timeIntervalSince1970: 1_795_000_000)

    func entry(_ meal: MealType, kcal: Double, protein: Double = 0, status: EntryStatus = .logged) -> FoodEntry {
        FoodEntry.new(at: at, meal: meal, method: .quick_add, status: status,
                      items: [EntryItem(name: "x", grams: nil, nutrients: Nutrients(kcal: kcal, proteinG: protein))])
    }

    func test_sections_are_always_the_four_meals_in_day_order() {
        let plan = DayPlan.make(entries: [], targets: nil)
        XCTAssertEqual(plan.sections.map(\.meal), [.breakfast, .lunch, .dinner, .snack])
        XCTAssertTrue(plan.sections.allSatisfy { $0.entries.isEmpty && $0.counted == .zero })
    }

    func test_unchecked_drafts_stay_in_their_section_but_are_not_counted() {
        let plan = DayPlan.make(entries: [entry(.dinner, kcal: 600), entry(.dinner, kcal: 700, status: .pending),
                                          entry(.snack, kcal: 100, status: .failed)], targets: nil)
        let dinner = plan.sections[2]
        XCTAssertEqual(dinner.entries.count, 2)
        XCTAssertEqual(dinner.counted.kcal, 600)
        XCTAssertEqual(dinner.uncounted.count, 1)
        XCTAssertEqual(plan.sections[3].counted.kcal, 0)
        XCTAssertEqual(plan.eaten.kcal, 600)
        XCTAssertEqual(plan.uncountedCount, 2)
    }

    func test_remaining_against_targets() {
        let t = Targets(kcal: 2000, proteinG: 150, carbsG: 0, fatG: 70)
        let plan = DayPlan.make(entries: [entry(.lunch, kcal: 500, protein: 40), entry(.dinner, kcal: 2000, protein: 120)], targets: t)
        XCTAssertEqual(plan.kcal.remaining, -500)
        XCTAssertEqual(plan.kcal.fraction, 1)                   // bar stops at full
        XCTAssertEqual(plan.protein.remaining, -10)
        XCTAssertNil(plan.carbs.target)                         // 0 means "not set"
        XCTAssertEqual(plan.carbs.fraction, 0)
        XCTAssertEqual(plan.fat.target, 70)
        XCTAssertEqual(plan.fat.remaining, 70)
    }

    func test_kcal_zero_means_no_targets() {
        let plan = DayPlan.make(entries: [entry(.lunch, kcal: 500)], targets: Targets(kcal: 0, proteinG: 0, carbsG: 0, fatG: 0))
        XCTAssertFalse(plan.hasTargets)
        XCTAssertNil(plan.kcal.remaining)
        XCTAssertEqual(plan.eaten.kcal, 500)
    }

    func test_quick_add_needs_kcal_and_names_itself() throws {
        let e = try XCTUnwrap(FoodEntry.quickAdd(name: "  ", kcal: 250, proteinG: 10, carbsG: nil, fatG: 5, at: at, meal: .snack))
        XCTAssertEqual(e.method, .quick_add)
        XCTAssertEqual(e.status, .logged)
        XCTAssertEqual(e.meal, .snack)
        XCTAssertEqual(e.title, "Quick add")
        XCTAssertEqual(e.totals, Nutrients(kcal: 250, proteinG: 10, fatG: 5))
        XCTAssertEqual(FoodEntry.quickAdd(name: "Bar", kcal: 250, proteinG: nil, carbsG: nil, fatG: nil, at: at, meal: .snack)?.title, "Bar")
        XCTAssertNil(FoodEntry.quickAdd(name: "Bar", kcal: 0, proteinG: nil, carbsG: nil, fatG: nil, at: at, meal: .snack))
        XCTAssertNil(FoodEntry.quickAdd(name: "Bar", kcal: -5, proteinG: nil, carbsG: nil, fatG: nil, at: at, meal: .snack))
        XCTAssertNil(FoodEntry.quickAdd(name: "Bar", kcal: 99_999_999, proteinG: nil, carbsG: nil, fatG: nil, at: at, meal: .snack))
        XCTAssertNil(FoodEntry.quickAdd(name: "Bar", kcal: 100, proteinG: -1, carbsG: nil, fatG: nil, at: at, meal: .snack))
    }

    func test_quick_add_counts_kcal_from_macros_when_kcal_is_empty() throws {
        // A home-made dish with known macros: 4 kcal per g protein and carbs, 9 per g fat.
        let e = try XCTUnwrap(FoodEntry.quickAdd(name: "Lasagne", kcal: 0, proteinG: 30, carbsG: 50, fatG: 10, at: at, meal: .dinner))
        XCTAssertEqual(e.totals, Nutrients(kcal: 410, proteinG: 30, carbsG: 50, fatG: 10))
        // Typed kcal wins over the macros.
        XCTAssertEqual(FoodEntry.quickAdd(name: "", kcal: 500, proteinG: 30, carbsG: 50, fatG: 10, at: at, meal: .dinner)?.totals.kcal, 500)
        XCTAssertNil(FoodEntry.quickAdd(name: "", kcal: 0, proteinG: 0, carbsG: nil, fatG: nil, at: at, meal: .dinner))
    }

    func test_quick_add_syncs_like_other_entries() throws {
        let store = try ExtrasStore(db: ExtrasDatabase.inMemory())
        try store.save(try XCTUnwrap(FoodEntry.quickAdd(name: "Bar", kcal: 250, proteinG: nil, carbsG: nil, fatG: nil, at: at, meal: .snack)))
        XCTAssertEqual(try store.dirty(kind: .food_entries).count, 1)
    }

    func test_recent_lists_each_food_once_newest_first_and_skips_drafts() throws {
        let store = try ExtrasStore(db: ExtrasDatabase.inMemory())
        func item(_ n: String, _ g: Double) -> EntryItem { EntryItem(name: n, grams: g, nutrients: Nutrients(kcal: g)) }
        func save(_ n: String, _ g: Double, _ day: Double, status: EntryStatus = .logged) throws {
            try store.save(FoodEntry.new(at: at.addingTimeInterval(day * 86400), meal: .lunch, method: .search, status: status, items: [item(n, g)]))
        }
        try save("Oats", 60, 0)
        try save("Rice", 200, 1)
        try save("Oats", 60, 2)               // same food and grams again
        try save("Oats", 80, 3)               // other portion counts separately
        try save("Pizza", 300, 4, status: .pending)
        let names = try store.recentEntries(limit: 10).map { "\($0.items[0].name) \($0.items[0].grams ?? 0)" }
        XCTAssertEqual(names, ["Oats 80.0", "Oats 60.0", "Rice 200.0"])
        XCTAssertEqual(try store.recentEntries(limit: 2).count, 2)
    }

    func test_relog_copies_items_with_new_ids_for_today_and_chosen_meal() throws {
        let store = try ExtrasStore(db: ExtrasDatabase.inMemory())
        var old = FoodEntry.new(at: at, meal: .lunch, method: .photo_ai,
                                items: [EntryItem(name: "Rice", grams: 200, nutrients: Nutrients(kcal: 260))])
        old.photoId = "p1"
        try store.save(old)
        let now = at.addingTimeInterval(3 * 86400)
        let copy = try store.relog(old, at: now, meal: .dinner)
        XCTAssertNotEqual(copy.id, old.id)
        XCTAssertNotEqual(copy.items[0].id, old.items[0].id)
        XCTAssertEqual(copy.items[0].grams, 200)
        XCTAssertEqual(copy.totals.kcal, 260)
        XCTAssertEqual(copy.meal, .dinner)
        XCTAssertEqual(copy.status, .logged)
        XCTAssertNil(copy.photoId)
        XCTAssertEqual(copy.method, .search)                    // not counted as an AI estimate
        XCTAssertEqual(try store.entries(on: now).count, 1)
    }
}
