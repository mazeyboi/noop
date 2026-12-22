import XCTest
@testable import NOOPExtras

/// The AI names the food and guesses the weight; the numbers come from a food the app knows.
final class FoodMatcherTests: XCTestCase {
    var store: ExtrasStore!

    override func setUpWithError() throws { store = try ExtrasStore(db: ExtrasDatabase.inMemory()) }

    func item(_ name: String, _ search: String?, grams: Double, kcal: Double, protein: Double = 0) -> FoodEstimate.Item {
        .init(name: name, grams: grams, kcal: kcal, proteinG: protein, search: search)
    }

    func match(_ items: [FoodEstimate.Item], _ p: StubProvider) async -> [EntryItem] {
        await FoodMatcher.match(FoodEstimate(items: items, confidence: .medium, note: ""), store: store, provider: p)
    }

    func test_numbers_come_from_the_database_and_the_weight_from_the_ai() async throws {
        let p = StubProvider([], replies: [.success(#"{"picks":[0]}"#)])
        let rice = item("Ris", "rice white cooked", grams: 200, kcal: 250, protein: 5)
        let first = try XCTUnwrap(FoodMatcher.candidates(for: rice, mine: []).first)
        let out = await match([rice], p)
        XCTAssertEqual(out.count, 1)
        XCTAssertEqual(out[0].name, "Ris")
        XCTAssertEqual(out[0].grams, 200)
        XCTAssertEqual(out[0].foodId, first.id)
        XCTAssertEqual(out[0].nutrients, first.per100.per100(toGrams: 200))
    }

    func test_dry_food_is_never_offered_for_a_cooked_one() {
        // Cooked rice is about 130 kcal per 100 g, dry rice about 360.
        let found = FoodMatcher.candidates(for: item("Ris", "rice white cooked", grams: 100, kcal: 0), mine: [])
        XCTAssertFalse(found.isEmpty)
        XCTAssertTrue(found.allSatisfy { $0.per100.kcal < 200 }, "\(found.map(\.name))")
    }

    func test_declined_match_keeps_grams_and_drops_ai_numbers() async {
        let p = StubProvider([], replies: [.success(#"{"picks":[-1]}"#)])
        let out = await match([item("Kylling", "chicken breast", grams: 150, kcal: 240, protein: 40)], p)
        XCTAssertNil(out[0].foodId)
        XCTAssertEqual(out[0].grams, 150)
        XCTAssertEqual(out[0].nutrients, .zero)
    }

    func test_food_the_database_lacks_needs_no_second_call() async {
        let p = StubProvider([])
        let out = await match([item("Frikadeller", "", grams: 150, kcal: 330), item("Leverpostej", nil, grams: 20, kcal: 50)], p)
        XCTAssertEqual(out.map(\.grams), [150, 20])
        XCTAssertEqual(out.map(\.nutrients), [.zero, .zero])
        XCTAssertEqual(p.replyCalls, 0)
    }

    func test_failed_or_odd_pick_never_costs_the_estimate() async {
        let chicken = item("Kylling", "chicken breast", grams: 150, kcal: 240)
        for reply in [Result<String, ProviderError>.failure(.offline), .success("sorry"), .success(#"{"picks":[0,1]}"#),
                      .success(#"{"picks":[99]}"#)] {
            let out = await match([chicken], StubProvider([], replies: [reply]))
            XCTAssertNil(out[0].foodId)
            XCTAssertEqual(out[0].grams, 150)
            XCTAssertEqual(out[0].nutrients, .zero)
        }
    }

    func test_previously_used_table_foods_rank_first_without_including_custom_nutrients() throws {
        let skyr = Food(id: "mine", name: "Skyr naturel", brand: "Arla", source: .custom,
                        per100: Nutrients(kcal: 63, proteinG: 11, carbsG: 4))
        let query = item("Skyr", "yogurt plain", grams: 200, kcal: 0)
        let reused = try XCTUnwrap(FoodMatcher.candidates(for: query, mine: []).last)
        let found = FoodMatcher.candidates(for: query, mine: [skyr, reused])
        XCTAssertEqual(found.first?.id, reused.id)
        XCTAssertFalse(found.contains { $0.id == skyr.id })
        XCTAssertTrue(found.count > 1)
    }

    func test_confirming_remembers_the_matched_food_so_it_is_offered_first_next_time() async throws {
        let p = StubProvider([], replies: [.success(#"{"picks":[0]}"#)])
        let rice = item("Ris", "rice white cooked", grams: 200, kcal: 250)
        let items = await match([rice], p)
        let id = try XCTUnwrap(items[0].foodId)
        var e = FoodEntry.new(at: Date(), meal: .dinner, method: .photo_ai, status: .pending, items: items)
        try store.save(e)
        XCTAssertNil(try store.food(id: id), "a draft must not add foods")
        e = try XCTUnwrap(store.entry(id: e.id))
        XCTAssertTrue(try store.confirmPhoto(e))
        XCTAssertEqual(try store.food(id: id)?.source, .generic)
        XCTAssertEqual(FoodMatcher.candidates(for: rice, mine: try store.recentFoods(limit: 50)).first?.id, id)
    }

    func test_source_label_tells_database_ai_and_own_numbers_apart() throws {
        let food = Food(id: "f", name: "Rice, cooked", source: .generic, per100: Nutrients(kcal: 130, carbsG: 28))
        let ai = FoodEstimate(items: [item("Sovs", nil, grams: 50, kcal: 100)], confidence: .low, note: "")
        let rice = food.item(grams: 200)
        XCTAssertEqual(rice.source(food: food, ai: ai), .database("Rice, cooked"))
        XCTAssertEqual(rice.portion(grams: 150)?.source(food: food, ai: ai), .database("Rice, cooked"))
        var changed = rice
        changed.nutrients.kcal = 400
        XCTAssertEqual(changed.source(food: food, ai: ai), .you)
        let sauce = ai.items[0].entryItem
        XCTAssertEqual(sauce.source(food: nil, ai: ai), .ai)
        XCTAssertEqual(sauce.portion(grams: 25)?.source(food: nil, ai: ai), .ai)
        var own = sauce
        own.nutrients.kcal = 10
        XCTAssertEqual(own.source(food: nil, ai: ai), .you)
        XCTAssertEqual(EntryItem(name: "x", grams: nil, nutrients: Nutrients(kcal: 5)).source(food: nil, ai: nil), .you)
    }

    func test_queue_stores_matched_items_and_keeps_the_raw_estimate() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let photos = try PhotoStore(directory: dir, store: store)
        var e = FoodEntry.new(at: Date(), meal: .dinner, method: .photo_ai, status: .pending)
        e.photoId = try photos.save(jpeg: sampleJPEG)
        try store.save(e)
        let est = FoodEstimate(items: [item("Ris", "rice white cooked", grams: 200, kcal: 250)], confidence: .high, note: "")
        let p = StubProvider([.success(est)], replies: [.success(#"{"picks":[0]}"#)])
        let ok = await EstimationQueue(store: store, photos: photos, provider: { p }).estimate(entryId: e.id)
        XCTAssertTrue(ok)
        let after = try XCTUnwrap(store.entry(id: e.id))
        XCTAssertNotNil(after.items[0].foodId)
        XCTAssertEqual(after.aiOriginal?.items[0].kcal, 250)
        XCTAssertTrue(after.needsReview)
    }

    func test_search_words_are_read_but_never_sent_to_soma() throws {
        let est = try FoodEstimate.parse(#"""
        {"items":[{"name":"Ris","search":"rice white cooked","grams":100,"kcal":130,"protein_g":3,"carbs_g":28,"fat_g":0}],
         "confidence":"high","note":""}
        """#)
        XCTAssertEqual(est.items[0].search, "rice white cooked")
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(est), as: UTF8.self).contains("search"))
    }

    func test_how_much_was_eaten_scales_every_item() throws {
        let items = [EntryItem(name: "a", grams: 200, nutrients: Nutrients(kcal: 300)),
                     EntryItem(name: "b", grams: nil, nutrients: Nutrients(kcal: 100))]
        let half = EntryItem.scaled(items, by: 0.5)
        XCTAssertEqual(half.map(\.grams), [100, nil])
        XCTAssertEqual(half.map(\.nutrients.kcal), [150, 50])
        XCTAssertEqual(half.map(\.id), items.map(\.id))
    }

    func test_estimate_again_uses_the_hint_and_a_failure_leaves_the_draft_alone() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let photos = try PhotoStore(directory: dir, store: store)
        var e = FoodEntry.new(at: Date(), meal: .dinner, method: .photo_ai, status: .pending)
        e.photoId = try photos.save(jpeg: sampleJPEG)
        try store.save(e)
        func est(_ grams: Double) -> FoodEstimate {
            FoodEstimate(items: [item("Sovs", "", grams: grams, kcal: 200)], confidence: .low, note: "")
        }
        let p = StubProvider([.success(est(100)), .failure(.offline), .success(est(300))])
        let queue = EstimationQueue(store: store, photos: photos, provider: { p })
        await queue.estimate(entryId: e.id)

        let failed = await queue.estimateAgain(entryId: e.id, hint: "made with cream")
        XCTAssertEqual(failed, .offline)
        XCTAssertEqual(try store.entry(id: e.id)?.items.first?.grams, 100)
        XCTAssertNil(try store.entry(id: e.id)?.hint)

        let worked = await queue.estimateAgain(entryId: e.id, hint: "made with cream")
        XCTAssertNil(worked)
        let after = try XCTUnwrap(store.entry(id: e.id))
        XCTAssertEqual(after.items.first?.grams, 300)
        XCTAssertEqual(after.totals, .zero)
        XCTAssertEqual(after.hint, "made with cream")
        XCTAssertTrue(after.needsReview)

        var rematched = after
        let sauce = try XCTUnwrap(GenericFoods.shared.search("sauce tomato").first)
        rematched.items[0] = try XCTUnwrap(after.items[0].usingFood(sauce))
        XCTAssertEqual(rematched.items[0].id, after.items[0].id)
        XCTAssertEqual(rematched.items[0].nutrients, sauce.per100.per100(toGrams: 300))
        XCTAssertTrue(try store.confirmPhoto(rematched, replacing: after))
        let late = await queue.estimateAgain(entryId: e.id, hint: "x")
        XCTAssertNotNil(late, "a logged meal is never replaced")
        XCTAssertEqual(p.calls, 3)
    }
}
