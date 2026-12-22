import Foundation

/// One relevance order for every food search (Frida, USDA, Open Food Facts): the plain everyday food first.
/// exact name > name + generic descriptor ("Egg, whole, raw") > first word is the query > the query is a later word
/// > the query only starts a word ("Eggplant" for "egg") > substring. Processed or rare descriptors, brand names and
/// long names rank lower; foods you logged before rank higher.
public enum FoodRanking {
    private static let processed: Set<String> = [
        "dried", "dry", "powder", "powdered", "dehydrated", "nog", "eggnog", "baby", "babyfood", "infant", "imitation",
        "substitute", "flavor", "flavored", "mix", "canned", "concentrate", "pasteurized", "frozen", "salted",
        "tørret", "pulver", "dybfrost", "tilsat",
        "sausage", "soup", "bouillon", "salad", "sandwich", "sauce", "spread", "pie", "nugget", "patty",
    ]
    /// Parts of the food and unusual species: not what "egg" means.
    private static let rare: Set<String> = ["white", "yolk", "duck", "goose", "quail", "turkey", "ostrich", "goat", "hvide", "blomme"]
    /// The plain way to buy and eat it.
    private static let plain: Set<String> = ["whole", "raw", "fresh", "chicken"]

    /// "eggs" and "egg" are the same word.
    private static func stem(_ w: Substring) -> String {
        let s = String(w)
        return s.count > 3 && s.hasSuffix("s") && !s.hasSuffix("ss") ? String(s.dropLast()) : s
    }

    static func stems(_ s: String) -> [String] { GenericFoods.words(s).map(stem) }

    private static func score(_ q: [String], _ name: String) -> Double? {
        let all = GenericFoods.words(name).map(stem)
        guard !all.isEmpty else { return nil }
        let head = GenericFoods.words(name.split(separator: ",").first.map(String.init) ?? name).map(stem)
        let wholeWords = q.allSatisfy(all.contains)
        var s: Double
        if all == q { s = 1000 }
        else if head == q { s = 800 }
        else if wholeWords && head.first == q[0] { s = 600 }
        else if wholeWords { s = 350 }
        else if q.allSatisfy({ qw in all.contains { $0.hasPrefix(qw) } }) { s = all.first?.hasPrefix(q[0]) == true ? 120 : 100 }
        else if name.lowercased().contains(q.joined(separator: " ")) { s = 40 }
        else { return nil }
        s -= Double(min(2, all.filter(processed.contains).count)) * 150
        s -= all.contains(where: rare.contains) ? 120 : 0
        s += Double(min(2, all.filter(plain.contains).count)) * 30
        if let first = name.split(separator: ",").first, first.count >= 3, first.uppercased() == first,
           first.contains(where: \.isLetter) { s -= 250 }                      // "BURGER KING", "QUAKER": a brand, not the food
        return s - Double(all.count) * 4 - Double(name.count) * 0.3             // shorter and more generic first
    }

    /// Nil when no name matches the query.
    public static func score(_ query: String, names: [String], logged: Bool = false) -> Double? {
        let q = GenericFoods.words(query).map(stem)
        guard !q.isEmpty, let best = names.compactMap({ score(q, $0) }).max() else { return nil }
        return best + (logged ? 250 : 0)
    }

    /// Matching foods, best first, identical names once. `logged` = lowercased names eaten before. `bonus` breaks ties (a preferred source).
    static func rank(_ candidates: [(food: Food, names: [String])], query: String, logged: Set<String> = [],
                     bonus: (Food) -> Double = { _ in 0 }) -> [Food] {
        var seen = Set<String>()
        return candidates.compactMap { c -> (Food, Double)? in
            let isLogged = c.names.contains { logged.contains($0.lowercased()) }
            return score(query, names: c.names, logged: isLogged).map { (c.food, $0 + bonus(c.food)) }
        }
        .sorted { $0.1 > $1.1 }
        .filter { seen.insert($0.0.name.lowercased()).inserted }
        .map(\.0)
    }

    public static func rank(_ foods: [Food], query: String, logged: Set<String> = []) -> [Food] {
        rank(foods.map { ($0, [$0.name]) }, query: query, logged: logged)
    }
}
