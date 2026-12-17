import XCTest
@testable import NOOPExtras

final class NutrientsTests: XCTestCase {
    func test_per100_scales_to_grams() {
        let chicken = Nutrients(kcal: 165, proteinG: 31, carbsG: 0, fatG: 3.6)
        let portion = chicken.per100(toGrams: 150)
        XCTAssertEqual(portion.kcal, 247.5, accuracy: 0.001)
        XCTAssertEqual(portion.proteinG, 46.5, accuracy: 0.001)
        XCTAssertEqual(portion.fatG, 5.4, accuracy: 0.001)
    }

    func test_sum_of_items() {
        let items = [
            EntryItem(name: "rice", grams: 200, nutrients: Nutrients(kcal: 260, carbsG: 56)),
            EntryItem(name: "beer", grams: 330, nutrients: Nutrients(kcal: 142, alcoholG: 12)),
        ]
        let total = EntryItem.total(items)
        XCTAssertEqual(total.kcal, 402, accuracy: 0.001)
        XCTAssertEqual(total.carbsG, 56, accuracy: 0.001)
        XCTAssertEqual(total.alcoholG, 12, accuracy: 0.001)
        XCTAssertEqual(EntryItem.total([]), .zero)
    }

    func test_meal_suggestion_boundaries() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Europe/Copenhagen")!
        func at(_ h: Int, _ m: Int) -> Date {
            cal.date(from: DateComponents(year: 2026, month: 11, day: 21, hour: h, minute: m))!
        }
        XCTAssertEqual(MealType.suggested(for: at(7, 0), calendar: cal), .breakfast)
        XCTAssertEqual(MealType.suggested(for: at(10, 29), calendar: cal), .breakfast)
        XCTAssertEqual(MealType.suggested(for: at(10, 30), calendar: cal), .lunch)
        XCTAssertEqual(MealType.suggested(for: at(14, 59), calendar: cal), .lunch)
        XCTAssertEqual(MealType.suggested(for: at(15, 0), calendar: cal), .snack)
        XCTAssertEqual(MealType.suggested(for: at(17, 30), calendar: cal), .dinner)
        XCTAssertEqual(MealType.suggested(for: at(21, 0), calendar: cal), .snack)
        XCTAssertEqual(MealType.suggested(for: at(2, 0), calendar: cal), .snack)
    }

    func test_adjusting_grams_scales_every_nutrient_and_preserves_identity() throws {
        let n = Nutrients(kcal: 200, proteinG: 12, carbsG: 20, fatG: 8, fiberG: 2, sugarG: 4, saltG: 1,
                          caffeineMg: 60, alcoholG: 2)
        let item = EntryItem(name: "Shake", grams: 250, nutrients: n, foodId: "drink")
        let half = try XCTUnwrap(item.portion(grams: 125))
        XCTAssertEqual(half.id, item.id)
        XCTAssertEqual(half.foodId, "drink")
        XCTAssertEqual(half.grams, 125)
        XCTAssertEqual(half.nutrients, Nutrients(kcal: 100, proteinG: 6, carbsG: 10, fatG: 4,
                                                 fiberG: 1, sugarG: 2, saltG: 0.5, caffeineMg: 30, alcoholG: 1))
        for grams: Double in [0, -1, .nan, .infinity, 1e100] {
            XCTAssertNil(item.portion(grams: grams))
        }
        XCTAssertNil(EntryItem(name: "Shake", grams: nil, nutrients: n).portion(grams: 125))
    }

    func test_oversized_numeric_input_cannot_overflow_food_display() {
        XCTAssertNil(NumberInput.parse("1e100"))
    }

    func test_entry_totals_follow_items() {
        var e = FoodEntry.new(at: Date(timeIntervalSince1970: 0), meal: .lunch, method: .quick_add)
        e.items = [EntryItem(name: "x", grams: nil, nutrients: Nutrients(kcal: 500))]
        XCTAssertEqual(e.totals.kcal, 500)
    }
}

extension NutrientsTests {
    func testReplacePhotoItemWithChosenFoodKeepsGramsAndIdentity() throws {
        let photo = EntryItem(name: "Skyr", grams: 150, nutrients: Nutrients(kcal: 130))
        let food = Food(name: "Natural skyr", brand: "Example", source: .off,
                        per100: Nutrients(kcal: 60, proteinG: 10, carbsG: 4, fatG: 0.2))
        let chosen = try XCTUnwrap(photo.usingFood(food))
        XCTAssertEqual(chosen.id, photo.id)
        XCTAssertEqual(chosen.foodId, food.id)
        XCTAssertEqual(chosen.name, food.displayName)
        XCTAssertEqual(chosen.grams, 150)
        XCTAssertEqual(chosen.nutrients.kcal, 90)
        XCTAssertEqual(chosen.nutrients.proteinG, 15)
        XCTAssertEqual(chosen.nutrients.carbsG, 6)
        XCTAssertEqual(chosen.nutrients.fatG, 0.3, accuracy: 0.001)
        XCTAssertEqual(photo.nutrients.kcal, 130)
        XCTAssertNil(EntryItem(name: "Unknown", grams: nil, nutrients: .zero).usingFood(food))
        XCTAssertNil(photo.usingFood(Food(name: "Broken", source: .custom, per100: Nutrients(kcal: -5))))
    }
}
