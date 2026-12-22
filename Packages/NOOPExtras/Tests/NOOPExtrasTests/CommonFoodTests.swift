import XCTest
@testable import NOOPExtras

final class CommonFoodTests: XCTestCase {
    private func first(_ q: String) -> String? { GenericFoods.shared.search(q).first?.name }

    func testEveryLineOfTheListResolvesToATableFood() {
        let lines = GenericFoods.commonLines()
        XCTAssertGreaterThan(lines.count, 150)
        XCTAssertEqual(Set(lines.map { $0[0] }).count, lines.count, "a name is used twice")
        for l in lines {
            let hit = GenericFoods.shared.find(l[0]).common.first { $0.name == l[0] }
            XCTAssertNotNil(hit, "\(l[0]): \(l[1]) is not in the table")
            XCTAssertGreaterThan(hit?.servingG ?? 0, 0, l[0])
            XCTAssertEqual(hit.map { $0.item(grams: $0.servingG ?? 0).isValidPortion }, true, "\(l[0]) can't be logged")
        }
    }

    func testTheEverydayFoodComesFirstInBothLanguages() {
        for (q, name) in [
            ("egg", "Egg"), ("eggs", "Egg"), ("eg", "Egg"), ("æg", "Egg"), ("boiled egg", "Boiled egg"), ("egg boiled", "Boiled egg"),
            ("spejlæg", "Fried egg"), ("røræg", "Scrambled eggs"), ("banan", "Banana"), ("mælk", "Milk, skimmed"), ("milk", "Milk, skimmed"),
            ("ris", "Rice, boiled"), ("rice", "Rice, boiled"), ("chicken", "Chicken breast, raw"), ("kylling", "Chicken breast, raw"),
            ("rugbrød", "Rye bread"), ("bread", "Rye bread"), ("havregryn", "Rolled oats"), ("ost", "Cheese, sliced 45+"),
            ("yoghurt", "Yoghurt, plain"), ("yogurt", "Yoghurt, plain"), ("oksekød", "Minced beef 5-10 %, raw"),
            ("minced beef", "Minced beef 5-10 %, raw"), ("laks", "Salmon, raw"), ("kaffe", "Coffee"), ("cola", "Cola"), ("skyr", "Skyr"),
            ("olive oil", "Olive oil"), ("kartof", "Potatoes, boiled"), ("beer", "Beer"), ("is", "Vanilla ice cream"),
        ] { XCTAssertEqual(first(q), name, q) }
    }

    func testOneWrongLetterStillFindsTheFood() {
        for (q, name) in [("bannana", "Banana"), ("chiken", "Chicken breast, raw"), ("rugbrod", "Rye bread"), ("yoghrt", "Yoghurt, plain")] {
            XCTAssertEqual(first(q), name, q)
        }
        XCTAssertTrue(GenericFoods.shared.search("xyzzy").isEmpty)
    }

    func testUsualIsWhatWasEatenOftenAroundThisTime() {
        let cal = Calendar(identifier: .gregorian)
        func entry(_ name: String, _ hour: Int, _ day: Int, _ g: Double = 100) -> FoodEntry {
            FoodEntry.new(at: cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour))!, meal: .breakfast, method: .search,
                          items: [EntryItem(name: name, grams: g, nutrients: Nutrients(kcal: g))])
        }
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 8))!
        let log = [entry("Oats", 8, 19, 60), entry("Skyr", 9, 19), entry("Steak", 19, 19), entry("Steak", 19, 18),
                   entry("Oats", 7, 18, 40), entry("Oats", 8, 17), entry("Skyr", 8, 16), entry("Banana", 8, 15)]
        let usual = FoodHistory.usual(at: now, in: log, calendar: cal)
        XCTAssertEqual(usual.map(\.title), ["Oats", "Skyr"])            // not the evening steak, not a food eaten once
        XCTAssertEqual(usual.first?.items.first?.grams, 60)            // the last amount
    }

    func testTheTablesComeAfterAndNothingIsShownTwice() {
        let hits = GenericFoods.shared.find("egg", limit: 40)
        XCTAssertFalse(hits.more.isEmpty)
        XCTAssertTrue(Set(hits.common.map(\.id)).isDisjoint(with: hits.more.map(\.id)))
        XCTAssertNil(hits.more.first { $0.name.contains("Distribution Program") })
        XCTAssertTrue(GenericFoods.shared.find("  ").common.isEmpty)
    }

    /// A common name is only a name: the log still points at the table food, so its numbers stay checkable.
    func testNumbersComeFromTheTable() throws {
        let egg = try XCTUnwrap(GenericFoods.shared.search("egg").first)
        XCTAssertEqual(egg.per100, GenericFoods.shared.food(id: egg.id)?.per100)
        XCTAssertTrue(egg.item(grams: 50).hasTableNutrition)
        XCTAssertEqual(GenericFoods.shared.common(id: egg.id)?.servingName, "1 egg")
    }

    func testHistoryFindsWhatWasEatenOnceWithTheLastAmount() {
        func entry(_ name: String, _ g: Double, _ id: String? = nil) -> FoodEntry {
            FoodEntry.new(at: Date(), meal: .lunch, method: .search,
                          items: [EntryItem(name: name, grams: g, nutrients: Nutrients(kcal: g), foodId: id)])
        }
        let log = [entry("Skyr Vanilla", 170), entry("Skyr vanilla", 200), entry("Egg", 100, "e"), entry("Bacon", 20)]
        XCTAssertEqual(FoodHistory.matches("sky", in: log).map(\.grams), [170])
        XCTAssertEqual(FoodHistory.matches("æg", in: log, ids: ["e"]).map(\.name), ["Egg"])
        XCTAssertTrue(FoodHistory.matches("", in: log).isEmpty)
    }
}
