import Foundation

public enum MealType: String, Codable, CaseIterable, Sendable, Identifiable {
    case breakfast, lunch, dinner, snack
    public var id: String { rawValue }
    public var title: String { rawValue.capitalized }

    /// The meal a log at `date` most likely belongs to (local time).
    public static func suggested(for date: Date, calendar: Calendar = .current) -> MealType {
        let c = calendar.dateComponents([.hour, .minute], from: date)
        let minutes = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        switch minutes {
        case (4 * 60)..<(10 * 60 + 30): return .breakfast
        case (10 * 60 + 30)..<(15 * 60): return .lunch
        case (17 * 60)..<(21 * 60): return .dinner
        default: return .snack
        }
    }
}

/// How an entry was made (synced as `method`; the dashboard uses it to see how often the AI needed fixing).
public enum EntryMethod: String, Codable, CaseIterable, Sendable {
    case photo_ai, barcode, search, quick_add, custom
}

public enum EntryStatus: String, Codable, Sendable {
    /// Counted in the day's totals.
    case logged
    /// A photo waiting for an estimate or for the user to confirm it.
    case pending
    /// The AI refused, or the request can't succeed as it is; needs a tap to retry or manual entry.
    case failed
}

public enum FoodSource: String, Codable, Sendable {
    case off, generic, custom, ai
}

public struct Food: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var brand: String?
    public var barcode: String?
    public var source: FoodSource
    public var per100: Nutrients
    public var servingG: Double?
    public var servingName: String?
    public var favourite: Bool
    public var updatedAt: Date
    public var deleted: Bool

    public init(id: String = UUID().uuidString, name: String, brand: String? = nil, barcode: String? = nil,
                source: FoodSource, per100: Nutrients, servingG: Double? = nil, servingName: String? = nil,
                favourite: Bool = false, updatedAt: Date = Date(), deleted: Bool = false) {
        self.id = id; self.name = name; self.brand = brand; self.barcode = barcode; self.source = source
        self.per100 = per100; self.servingG = servingG; self.servingName = servingName
        self.favourite = favourite; self.updatedAt = updatedAt; self.deleted = deleted
    }

    public var displayName: String {
        [name, brand ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// An entry item for `grams` of this food.
    public func item(grams: Double) -> EntryItem {
        EntryItem(name: name, grams: grams, nutrients: per100.per100(toGrams: grams), foodId: id)
    }
}

public struct EntryItem: Codable, Equatable, Hashable, Identifiable, Sendable {
    /// Stable identity for editing lists (older stored items without one get a fresh id on decode).
    public var id: String
    public var name: String
    public var grams: Double?
    public var nutrients: Nutrients
    public var foodId: String?

    public init(id: String = UUID().uuidString, name: String, grams: Double?, nutrients: Nutrients, foodId: String? = nil) {
        self.id = id; self.name = name; self.grams = grams; self.nutrients = nutrients; self.foodId = foodId
    }

    private enum CodingKeys: String, CodingKey { case id, name, grams, nutrients, foodId }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        name = try c.decode(String.self, forKey: .name)
        grams = try c.decodeIfPresent(Double.self, forKey: .grams)
        nutrients = try c.decode(Nutrients.self, forKey: .nutrients)
        foodId = try c.decodeIfPresent(String.self, forKey: .foodId)
    }

    /// Broad input limits for a single portion, including zero-calorie drinks.
    public var isValidPortion: Bool {
        let n = nutrients
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              [n.kcal, n.proteinG, n.carbsG, n.fatG, n.fiberG, n.sugarG, n.saltG, n.caffeineMg, n.alcoholG]
                .allSatisfy({ (0...100_000).contains($0) }) else { return false }
        guard let grams else { return n != .zero }
        // Allow a little rounding on item weights and independently rounded macros.
        return grams > 0 && grams <= 10_000 && n.kcal <= 10 * grams + 2
            && n.proteinG + n.carbsG + n.fatG + n.alcoholG <= grams + 2
            && n.fiberG <= grams + 2
    }

    /// The wearer selects the matching product. Never infer a brand from an image.
    public func usingFood(_ food: Food) -> EntryItem? {
        guard let grams else { return nil }
        var matched = food.item(grams: grams)
        matched.id = id
        matched.name = food.displayName
        return matched.isValidPortion ? matched : nil
    }

    /// Use the original portion as the scale reference so changing grams adjusts every nutrient.
    public func portion(grams newWeight: Double) -> EntryItem? {
        guard let grams, grams > 0 else { return nil }
        var result = self
        result.grams = newWeight
        result.nutrients = nutrients.scaled(by: newWeight / grams)
        return result.isValidPortion ? result : nil
    }

    public static func total(_ items: [EntryItem]) -> Nutrients { items.reduce(.zero) { $0 + $1.nutrients } }
}

public struct FoodEntry: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var at: Date
    public var meal: MealType
    public var method: EntryMethod
    public var status: EntryStatus
    public var items: [EntryItem]
    public var photoId: String?
    public var hint: String?
    /// The AI's first estimate, kept unchanged after Oliver edits the entry.
    public var aiOriginal: FoodEstimate?
    public var aiProvider: String?
    public var aiModel: String?
    public var confidence: FoodEstimate.Confidence?
    public var note: String?
    /// True once Oliver changed anything the AI (or a lookup) filled in. His edits always win.
    public var edited: Bool
    public var error: String?
    public var attempts: Int
    public var updatedAt: Date
    public var deleted: Bool
    /// Display only, never stored or sent: the totals after a Soma correction.
    public internal(set) var somaTotals: Nutrients? = nil
    /// Set by the store when this save or delete replaces a Soma correction Oliver saw. Sent, omitted when nil.
    public internal(set) var replacesFix: Bool? = nil

    enum CodingKeys: String, CodingKey {
        case id, at, meal, method, status, items, photoId, hint, aiOriginal, aiProvider, aiModel, confidence, note,
             edited, error, attempts, updatedAt, deleted, replacesFix = "replaces_fix"
    }

    /// Keep the existing wire status for both offline photos and reviewable drafts.
    public var needsReview: Bool { !deleted && status == .pending && aiOriginal != nil }
    var needsEstimate: Bool { !deleted && status == .pending && aiOriginal == nil }

    /// Always the sum of the items, including draft amounts shown in the editor.
    public var totals: Nutrients { EntryItem.total(items) }
    /// What the day shows and counts: Soma's correction when there is one.
    public var shownTotals: Nutrients { somaTotals ?? totals }

    public static func new(id: String = UUID().uuidString, at: Date, meal: MealType, method: EntryMethod,
                           status: EntryStatus = .logged, items: [EntryItem] = []) -> FoodEntry {
        FoodEntry(id: id, at: at, meal: meal, method: method, status: status, items: items, photoId: nil,
                  hint: nil, aiOriginal: nil, aiProvider: nil, aiModel: nil, confidence: nil, note: nil,
                  edited: false, error: nil, attempts: 0, updatedAt: at, deleted: false)
    }

    public var title: String {
        if items.isEmpty { return status == .logged ? "Quick add" : "Photo" }
        let names = items.map(\.name)
        return names.count <= 2 ? names.joined(separator: ", ") : "\(names[0]), \(names[1]) +\(names.count - 2)"
    }
}

public struct SavedMeal: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var items: [EntryItem]
    public var updatedAt: Date
    public var deleted: Bool

    public init(id: String = UUID().uuidString, name: String, items: [EntryItem], updatedAt: Date = Date(),
                deleted: Bool = false) {
        self.id = id; self.name = name; self.items = items; self.updatedAt = updatedAt; self.deleted = deleted
    }
}

public struct Targets: Codable, Equatable, Sendable {
    public var kcal: Double
    public var proteinG: Double
    public var carbsG: Double
    public var fatG: Double
    public var fiberG: Double?
    public var caffeineMaxMg: Double?
    public var alcoholMaxG: Double?
    public var updatedAt: Date

    public init(kcal: Double, proteinG: Double, carbsG: Double, fatG: Double, fiberG: Double? = nil,
                caffeineMaxMg: Double? = nil, alcoholMaxG: Double? = nil, updatedAt: Date = Date()) {
        self.kcal = kcal; self.proteinG = proteinG; self.carbsG = carbsG; self.fatG = fatG
        self.fiberG = fiberG; self.caffeineMaxMg = caffeineMaxMg; self.alcoholMaxG = alcoholMaxG
        self.updatedAt = updatedAt
    }
}
