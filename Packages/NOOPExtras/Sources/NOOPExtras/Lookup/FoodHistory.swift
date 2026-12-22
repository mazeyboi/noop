import Foundation

/// What you ate before is the best guess at what you are looking for, with the amount you had last time.
public enum FoodHistory {
    /// What you often eat around this time of day: logged at least twice within two hours of the clock, most often first.
    public static func usual(at now: Date, in entries: [FoodEntry], calendar: Calendar = .current, limit: Int = 3) -> [FoodEntry] {
        func minutes(_ d: Date) -> Int { calendar.component(.hour, from: d) * 60 + calendar.component(.minute, from: d) }
        let clock = minutes(now)
        var groups: [String: [FoodEntry]] = [:]
        for e in entries where !e.items.isEmpty {
            let gap = abs(minutes(e.at) - clock)
            if min(gap, 1_440 - gap) <= 120 { groups[e.title.lowercased(), default: []].append(e) }
        }
        // The newest one stands for the group, so it brings the last amounts.
        return groups.values.filter { $0.count > 1 }.sorted { ($0.count, $0[0].at) > ($1.count, $1[0].at) }.prefix(limit).map { $0[0] }
    }

    /// Items from `entries` (newest first) whose name matches, or that are one of the table foods in `ids`. Each food once.
    public static func matches(_ query: String, in entries: [FoodEntry], ids: Set<String> = [], limit: Int = 5) -> [EntryItem] {
        let q = GenericFoods.words(query)
        guard !q.isEmpty else { return [] }
        var seen = Set<String>(), found: [EntryItem] = []
        for item in entries.flatMap(\.items) where (item.grams ?? 0) > 0 && !item.needsFoodMatch {
            let words = GenericFoods.words(item.name)
            guard item.foodId.map(ids.contains) == true || q.allSatisfy({ w in words.contains { $0.hasPrefix(w) } }),
                  seen.insert(item.name.lowercased()).inserted else { continue }
            found.append(item)
            if found.count == limit { break }
        }
        return found
    }
}
