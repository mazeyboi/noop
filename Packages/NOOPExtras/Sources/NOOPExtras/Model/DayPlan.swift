import Foundation

/// One progress line of the "remaining today" header.
public struct TargetProgress: Equatable, Sendable {
    public var eaten: Double
    public var target: Double?
    /// Target minus eaten; negative once over. Nil without a target.
    public var remaining: Double? { target.map { $0 - eaten } }
    /// 0...1 for a bar; 0 without a target.
    public var fraction: Double { target.map { $0 > 0 ? min(max(eaten / $0, 0), 1) : 0 } ?? 0 }
}

public struct MealSection: Equatable, Sendable {
    public var meal: MealType
    /// Everything in the section, including photo drafts waiting for a check.
    public var entries: [FoodEntry]
    public var counted: Nutrients
    public var uncounted: [FoodEntry] { entries.filter { $0.status != .logged } }
}

/// The day screen's numbers. Only logged entries count; drafts stay visible in their section.
public struct DayPlan: Equatable, Sendable {
    public var sections: [MealSection]
    public var eaten: Nutrients
    public var hasTargets: Bool
    public var kcal: TargetProgress
    public var protein: TargetProgress
    public var carbs: TargetProgress
    public var fat: TargetProgress
    public var uncountedCount: Int

    /// `targets.kcal <= 0` means "not set"; a carbs or fat target of 0 means that one is not set.
    public static func make(entries: [FoodEntry], targets: Targets?) -> DayPlan {
        let sections = [MealType.breakfast, .lunch, .dinner, .snack].map { meal -> MealSection in
            let inMeal = entries.filter { !$0.deleted && $0.meal == meal }
            return MealSection(meal: meal, entries: inMeal,
                               counted: inMeal.filter { $0.status == .logged }.map(\.totals).reduce(.zero, +))
        }
        let eaten = sections.map(\.counted).reduce(.zero, +)
        let t = (targets?.kcal ?? 0) > 0 ? targets : nil
        func target(_ v: Double?) -> Double? { (v ?? 0) > 0 ? v : nil }
        return DayPlan(sections: sections, eaten: eaten, hasTargets: t != nil,
                       kcal: TargetProgress(eaten: eaten.kcal, target: t?.kcal),
                       protein: TargetProgress(eaten: eaten.proteinG, target: target(t?.proteinG)),
                       carbs: TargetProgress(eaten: eaten.carbsG, target: target(t?.carbsG)),
                       fat: TargetProgress(eaten: eaten.fatG, target: target(t?.fatG)),
                       uncountedCount: sections.reduce(0) { $0 + $1.uncounted.count })
    }
}

extension FoodEntry {
    /// A manual entry: kcal, or macros to count it from (4/4/9); a missing name becomes "Quick add". Nil if not sensible.
    public static func quickAdd(name: String, kcal: Double, proteinG: Double?, carbsG: Double?, fatG: Double?,
                                at: Date, meal: MealType) -> FoodEntry? {
        let kcal = kcal > 0 ? kcal : 4 * (proteinG ?? 0) + 4 * (carbsG ?? 0) + 9 * (fatG ?? 0)
        guard kcal > 0 else { return nil }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let item = EntryItem(name: trimmed.isEmpty ? "Quick add" : trimmed, grams: nil,
                             nutrients: Nutrients(kcal: kcal, proteinG: proteinG ?? 0, carbsG: carbsG ?? 0, fatG: fatG ?? 0))
        guard item.isValidPortion else { return nil }
        return .new(at: at, meal: meal, method: .quick_add, items: [item])
    }
}

extension ExtrasStore {
    /// Logged entries, newest first, one per distinct food-and-grams list (what "Recent" offers to log again).
    public func recentEntries(limit: Int) throws -> [FoodEntry] {
        let rows = try db.read { db in
            try String.fetchAll(db, sql: "SELECT json FROM entry WHERE NOT deleted AND status = 'logged' ORDER BY at DESC LIMIT 300")
        }
        var seen = Set<String>()
        var result: [FoodEntry] = []
        for json in rows {
            let e = try ExtrasCodec.dbDecoder.decode(FoodEntry.self, from: Data(json.utf8))
            guard !e.items.isEmpty else { continue }
            let key = e.items.map { "\($0.name.lowercased())|\($0.grams ?? -1)|\($0.nutrients.kcal)" }.joined(separator: ";")
            guard seen.insert(key).inserted else { continue }
            result.append(e)
            if result.count == limit { break }
        }
        return result
    }

    /// The same foods and grams again, as a new entry at `at`. A photo estimate becomes a plain table entry.
    @discardableResult
    public func relog(_ old: FoodEntry, at: Date, meal: MealType) throws -> FoodEntry {
        let items = old.items.map { item -> EntryItem in
            var copy = item
            copy.id = UUID().uuidString
            return copy
        }
        let e = FoodEntry.new(at: at, meal: meal, method: old.method == .photo_ai ? .search : old.method, items: items)
        try save(e)
        return e
    }
}
