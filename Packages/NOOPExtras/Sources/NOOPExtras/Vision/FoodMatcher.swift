import CoreFoundation
import Foundation

/// Links the foods the AI saw to foods the app knows, so calories and macros come from a food table and only
/// the weight is a guess. Unmatched foods keep their name and the estimated weight for review.
public enum FoodMatcher {
    static let maxCandidates = 10

    static let pickSystem = """
    You match foods from a meal to entries in a food table. For each food choose the number of the entry that is \
    the same food in the same state (raw, cooked, dried, fried), or -1 when none is. Prefer an entry marked \
    "used before" when it is the same food. A wrong match is worse than -1.
    Answer with the JSON object only: {"picks":[0,2,-1]}, one number per food, in order.
    """

    /// Foods that could be `item`, with entries used before first. Keep preparation terms in the query.
    static func candidates(for item: FoodEstimate.Item, mine: [Food]) -> [Food] {
        guard item.grams > 0 else { return [] }
        let search = GenericFoods.words(item.search ?? "")
        let table = GenericFoods.shared.search(search.joined(separator: " "), limit: 100)
        let used = Set(mine.map(\.id))
        return Array((table.filter { used.contains($0.id) } + table.filter { !used.contains($0.id) }).prefix(maxCandidates))
    }

    /// Never fails. Without a usable match, the user can choose a table entry in review.
    static func match(_ est: FoodEstimate, store: ExtrasStore, provider: FoodVisionProvider) async -> [EntryItem] {
        let plain = est.items.map { EntryItem(name: $0.name, grams: $0.grams, nutrients: .zero).requiringFoodMatch() }
        let mine = ((try? store.favourites()) ?? []) + ((try? store.recentFoods(limit: 200)) ?? [])
        var seen = Set<String>()
        let known = mine.filter { seen.insert($0.id).inserted }
        let options = est.items.map { candidates(for: $0, mine: known) }
        let asked = options.indices.filter { !options[$0].isEmpty }
        guard !asked.isEmpty else { return plain }

        var text = ""
        for (n, i) in asked.enumerated() {
            text += "Food \(n): \(est.items[i].name) (\(est.items[i].search ?? ""))\n"
            for (o, f) in options[i].enumerated() {
                text += "  \(o): \(f.displayName)\(seen.contains(f.id) ? " [used before]" : "")\n"
            }
        }
        guard let reply = try? await provider.reply(system: pickSystem, text: text, image: nil, schema: .picks),
              let picks = parsePicks(reply), picks.count == asked.count else { return plain }
        var items = plain
        for (n, i) in asked.enumerated() where options[i].indices.contains(picks[n]) {
            var linked = options[i][picks[n]].item(grams: est.items[i].grams)
            linked.name = plain[i].name
            if linked.isValidPortion { items[i] = linked }
        }
        return items
    }

    static func parsePicks(_ text: String) -> [Int]? {
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end,
              let obj = try? JSONSerialization.jsonObject(with: Data(text[start...end].utf8)) as? [String: Any]
        else { return nil }
        guard let values = obj["picks"] as? [NSNumber] else { return nil }
        let picks = values.compactMap { value -> Int? in
            guard CFGetTypeID(value) != CFBooleanGetTypeID() else { return nil }
            return Int(exactly: value.doubleValue)
        }
        return picks.count == values.count ? picks : nil
    }
}

/// Where an item's numbers come from, shown beside it.
public enum ItemSource: Equatable, Sendable {
    case database(String), ai, you
}

extension EntryItem {
    /// `food` is what `foodId` points at. Numbers changed by hand belong to the person, whatever they started as.
    public func source(food: Food?, ai: FoodEstimate?) -> ItemSource {
        func same(_ a: Nutrients, _ b: Nutrients) -> Bool {
            abs(a.kcal - b.kcal) < 0.5 && abs(a.proteinG - b.proteinG) < 0.1
                && abs(a.carbsG - b.carbsG) < 0.1 && abs(a.fatG - b.fatG) < 0.1
        }
        guard let grams, grams > 0 else { return .you }
        if let food { return same(nutrients, food.per100.per100(toGrams: grams)) ? .database(food.displayName) : .you }
        let fromAI = ai?.items.contains { $0.grams > 0 && same(nutrients, $0.nutrients.scaled(by: grams / $0.grams)) }
        return fromAI == true ? .ai : .you
    }

    /// Only part of the plate was eaten: every item shrinks by the same share.
    public static func scaled(_ items: [EntryItem], by share: Double) -> [EntryItem] {
        items.map { i in
            var i = i
            i.grams = i.grams.map { $0 * share }
            i.nutrients = i.nutrients.scaled(by: share)
            return i
        }
    }
}
