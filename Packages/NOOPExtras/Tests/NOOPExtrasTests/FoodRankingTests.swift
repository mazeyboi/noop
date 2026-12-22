import XCTest
@testable import NOOPExtras

final class FoodRankingTests: XCTestCase {
    func test_compound_and_processed_names_rank_below_the_plain_one() {
        let plain = FoodRanking.score("egg", names: ["Egg, whole, raw, fresh"])!
        XCTAssertGreaterThan(plain, FoodRanking.score("egg", names: ["Eggplant, raw"])!)
        XCTAssertGreaterThan(plain, FoodRanking.score("egg", names: ["Egg, whole, dried"])!)
        XCTAssertGreaterThan(plain, FoodRanking.score("egg", names: ["Eggnog"])!)
        XCTAssertGreaterThan(plain, FoodRanking.score("egg", names: ["Babyfood, egg yolks"])!)
        XCTAssertGreaterThan(FoodRanking.score("egg", names: ["Egg"])!, plain)          // exact name first
        XCTAssertGreaterThan(plain, FoodRanking.score("egg", names: ["Pork, minced and bound with flour and egg"])!)
        XCTAssertNil(FoodRanking.score("egg", names: ["Banana, raw"]))
    }

    func test_what_you_logged_before_moves_up_and_duplicates_go() {
        let a = Food(id: "1", name: "Egg, whole, boiled", source: .generic, per100: Nutrients(kcal: 155))
        let b = Food(id: "2", name: "Egg, whole, raw", source: .generic, per100: Nutrients(kcal: 143))
        let dup = Food(id: "3", name: "egg, whole, raw", source: .generic, per100: Nutrients(kcal: 143))
        XCTAssertEqual(FoodRanking.rank([a, b, dup], query: "egg").map(\.id), ["2", "1"])
        XCTAssertEqual(FoodRanking.rank([a, b], query: "egg", logged: ["egg, whole, boiled"]).map(\.id), ["1", "2"])
    }
}
