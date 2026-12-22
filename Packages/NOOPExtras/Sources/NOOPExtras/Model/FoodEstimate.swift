import Foundation

/// What an AI provider returns for one meal photo. Every provider adapter produces this same shape.
public struct FoodEstimate: Codable, Equatable, Sendable {
    public enum Confidence: String, Codable, Sendable { case low, medium, high }

    public struct Item: Codable, Equatable, Sendable {
        public var name: String
        public var grams: Double
        public var kcal: Double
        public var proteinG: Double
        public var carbsG: Double
        public var fatG: Double
        public var fiberG: Double
        public var caffeineMg: Double
        public var alcoholG: Double
        var identificationOnly = false
        /// English search words for the food table; used once to find the food, never stored or synced.
        public var search: String?

        private enum CodingKeys: String, CodingKey {
            case name, grams, kcal, proteinG, carbsG, fatG, fiberG, caffeineMg, alcoholG
        }

        public init(name: String, grams: Double, kcal: Double, proteinG: Double = 0, carbsG: Double = 0,
                    fatG: Double = 0, fiberG: Double = 0, caffeineMg: Double = 0, alcoholG: Double = 0,
                    search: String? = nil) {
            self.name = name; self.grams = grams; self.kcal = kcal; self.proteinG = proteinG
            self.carbsG = carbsG; self.fatG = fatG; self.fiberG = fiberG
            self.caffeineMg = caffeineMg; self.alcoholG = alcoholG; self.search = search
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let kcal = try c.decodeIfPresent(Double.self, forKey: .kcal)
            try self.init(name: c.decode(String.self, forKey: .name), grams: c.decode(Double.self, forKey: .grams),
                          kcal: kcal ?? 0, proteinG: c.decodeIfPresent(Double.self, forKey: .proteinG) ?? 0,
                          carbsG: c.decodeIfPresent(Double.self, forKey: .carbsG) ?? 0,
                          fatG: c.decodeIfPresent(Double.self, forKey: .fatG) ?? 0,
                          fiberG: c.decodeIfPresent(Double.self, forKey: .fiberG) ?? 0,
                          caffeineMg: c.decodeIfPresent(Double.self, forKey: .caffeineMg) ?? 0,
                          alcoholG: c.decodeIfPresent(Double.self, forKey: .alcoholG) ?? 0)
            identificationOnly = kcal == nil
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(name, forKey: .name)
            try c.encode(grams, forKey: .grams)
            guard !identificationOnly else { return }
            try c.encode(kcal, forKey: .kcal)
            try c.encode(proteinG, forKey: .proteinG)
            try c.encode(carbsG, forKey: .carbsG)
            try c.encode(fatG, forKey: .fatG)
            try c.encode(fiberG, forKey: .fiberG)
            try c.encode(caffeineMg, forKey: .caffeineMg)
            try c.encode(alcoholG, forKey: .alcoholG)
        }

        public var nutrients: Nutrients {
            Nutrients(kcal: kcal, proteinG: proteinG, carbsG: carbsG, fatG: fatG, fiberG: fiberG,
                      caffeineMg: caffeineMg, alcoholG: alcoholG)
        }

        public var entryItem: EntryItem { EntryItem(name: name, grams: grams, nutrients: nutrients) }
    }

    public var items: [Item]
    public var confidence: Confidence
    public var note: String

    public init(items: [Item], confidence: Confidence, note: String) {
        self.items = items; self.confidence = confidence; self.note = note
    }

    /// Totals are always recomputed from the items; a model's own "total" is never trusted.
    public var totals: Nutrients { items.reduce(.zero) { $0 + $1.nutrients } }
}
