import Foundation

public enum HealthType: String, Codable, Sendable { case weight, dose, note, illness, migraine }
public enum ProductKind: String, Codable, Sendable { case medicine, supplement }
public enum DoseStatus: String, Codable, Sendable { case taken, skipped }

func healthID(_ id: String) -> Bool { UUID(uuidString: id)?.uuidString.lowercased() == id }

func nonblank(_ s: String?) -> Bool {
    !(s ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
}

public struct HealthProduct: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let kind: ProductKind
    public let amount: String
    public let asNeeded: Bool
    private let slots: [String]?

    enum CodingKeys: String, CodingKey { case id, name, kind, amount, asNeeded = "as_needed", slots }

    public var plannedSlots: [String] { asNeeded ? [] : slots ?? ["daily"] }
}

public struct HealthData: Codable, Equatable, Sendable {
    public let type: HealthType
    public internal(set) var version = 0
    public var at: Date
    public var kg: Double?
    public var text: String?
    public var severity: Int?
    public internal(set) var productID: String?
    public internal(set) var name: String?
    public internal(set) var kind: ProductKind?
    public internal(set) var slot: String?
    public var amount: String?
    public var status: DoseStatus?
    public var note: String?
    /// Set when this edit began from a value Soma had corrected, so Soma drops that older correction.
    public internal(set) var replacesFix: Bool?

    enum CodingKeys: String, CodingKey {
        case type, version, at, kg, text, severity, productID = "product_id", name, kind, slot, amount, status, note,
             replacesFix = "replaces_fix"
    }

    public var valid: Bool {
        guard at.timeIntervalSince1970 >= 946684800 else { return false }
        switch type {
        case .weight: return (20...300).contains(kg ?? 0)
        case .note: return nonblank(text)
        case .illness, .migraine: return nonblank(text) && (1...10).contains(severity ?? 0)
        case .dose:
            return healthID(productID ?? "") && nonblank(name) && kind != nil && status != nil
                && (slot == nil || nonblank(slot)) && amount != nil && (status == .skipped || nonblank(amount))
        }
    }
}

/// A typed SyncRecord. Only this original phone value is ever sent.
public struct HealthEntry: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public internal(set) var updatedAt: Date
    public internal(set) var deleted: Bool
    public var data: HealthData

    enum CodingKeys: String, CodingKey { case id, updatedAt = "updated_at", deleted, data }

    public init(type: HealthType, at: Date) {
        id = UUID().uuidString.lowercased()
        updatedAt = at
        deleted = false
        data = HealthData(type: type, at: at)
    }

    public init(product: HealthProduct, slot: String?, at: Date, status: DoseStatus) {
        self.init(type: .dose, at: at)
        data.productID = product.id
        data.name = product.name
        data.kind = product.kind
        data.slot = slot
        data.amount = product.amount
        data.status = status
    }
}

struct HealthCorrection: Codable, Equatable, Sendable {
    let id: String
    let fix: [String: JSONValue]

    var at: Date? { fix["at"]?.stringValue.flatMap(ExtrasCodec.parseWireDate) }

    func validate() throws {
        guard healthID(id), !fix.isEmpty else { throw SyncError.invalidResponse }
        // On a replacement phone the read layer can arrive before the restored originals.
        for (field, value) in fix {
            switch (field, value) {
            case ("at", .string) where at != nil,
                 ("hidden", .bool), ("conflict", .bool),
                 ("kg", .number(20...300)),
                 ("amount", .string), ("note", .string),
                 ("status", .string("taken")), ("status", .string("skipped")):
                continue
            case ("text", .string(let text)) where nonblank(text):
                continue
            case ("severity", .number(let n)) where (1...10).contains(n) && n.rounded() == n:
                continue
            default:
                throw SyncError.invalidResponse
            }
        }
    }
}

/// A Soma correction of a food entry or a NOOP drink. Shown over the phone's record, never written into it.
struct FoodCorrection: Codable, Equatable, Sendable {
    let kind: String
    let id: String
    let fix: [String: JSONValue]

    /// Only known keys with the right type. Anything else is ignored rather than failing the sync.
    var usableFix: [String: JSONValue] {
        let numbers: Set<String>
        switch kind {
        case "food_entries": numbers = ["kcal", "proteinG", "carbsG", "fatG"]
        case "noop_intake": numbers = ["mg", "ml"]
        default: return [:]
        }
        guard nonblank(id) else { return [:] }
        return fix.filter { key, value in
            switch value {
            case .bool: return key == "hidden"
            case .number(let n): return numbers.contains(key) && n.isFinite && n >= 0
            default: return false
            }
        }
    }
}

struct HealthReply: Codable, Sendable {
    let products: [HealthProduct]
    let corrections: [HealthCorrection]
    var foodCorrections: [FoodCorrection] = []

    enum CodingKeys: String, CodingKey { case products, corrections, foodCorrections = "food_corrections" }

    init(products: [HealthProduct], corrections: [HealthCorrection], foodCorrections: [FoodCorrection] = []) {
        self.products = products; self.corrections = corrections; self.foodCorrections = foodCorrections
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        products = try c.decode([HealthProduct].self, forKey: .products)
        corrections = try c.decode([HealthCorrection].self, forKey: .corrections)
        foodCorrections = try c.decodeIfPresent([FoodCorrection].self, forKey: .foodCorrections) ?? []
    }
}

public struct DisplayHealthEntry: Identifiable, Sendable {
    public var id: String { source.id }
    public let source: HealthEntry
    public let value: HealthData
    public let corrected: Bool
    public let conflict: Bool
    public let rejectedVersion: Int?

    init?(_ source: HealthEntry, correction: HealthCorrection?, rejectedVersion: Int? = nil) throws {
        self.rejectedVersion = rejectedVersion
        let fix = correction?.fix ?? [:]
        self.source = source
        corrected = !fix.isEmpty
        var needsReview = rejectedVersion != nil || fix["conflict"] == .bool(true) || (source.deleted && corrected && fix["hidden"] != .bool(true))
        if !needsReview && (source.deleted || fix["hidden"] == .bool(true)) { return nil }
        if corrected {
            let editable: Set<String>
            switch source.data.type {
            case .weight: editable = ["kg"]
            case .dose: editable = ["amount", "status", "note"]
            case .note: editable = ["text"]
            case .illness, .migraine: editable = ["text", "severity"]
            }
            guard Set(fix.keys).isSubset(of: editable.union(["hidden", "conflict", "at"])) else {
                throw SyncError.invalidResponse
            }
            let fields = try ExtrasCodec.data(source.data).merging(fix) { _, edited in edited }
            guard let effective = try? ExtrasCodec.decode(HealthData.self, from: fields) else {
                throw SyncError.invalidResponse
            }
            // The phone may have edited a skipped dose while the server marked it taken.
            // Keep the rest of the day readable until the user resolves this one entry.
            if !effective.valid {
                guard effective.type == .dose, effective.status == .taken, !nonblank(effective.amount)
                else { throw SyncError.invalidResponse }
                needsReview = true
            }
            value = effective
        } else {
            value = source.data
        }
        conflict = needsReview
    }

    /// What an edit starts from: the shown value. Editing a Soma-corrected entry replaces that correction.
    public var editable: HealthEntry {
        var entry = source
        entry.data = value
        entry.data.replacesFix = corrected ? true : nil
        return entry
    }

    /// What a delete sends: the phone's own record, replacing a Soma correction like an edit does.
    public var deletion: HealthEntry {
        var entry = source
        entry.data.replacesFix = corrected ? true : nil
        return entry
    }
}

public struct DoseRow: Identifiable {
    public let product: HealthProduct?
    public let slot: String?
    public let entry: DisplayHealthEntry?
    public var id: String { entry?.id ?? "\(product?.id ?? "")-\(slot ?? "")" }
}

public struct HealthDay: Sendable {
    public let entries: [DisplayHealthEntry]
    public let products: [HealthProduct]
    public let pending: Int
    public let refreshedAt: Date?
    public let reviewDate: Date?

    /// Doses on today's plan, and how many of them have an entry. Extra doses don't count.
    public var planned: (done: Int, total: Int) {
        let plan = products.flatMap { p in p.plannedSlots.map { (p.id, $0) } }
        let done = plan.filter { id, slot in entries.contains { $0.value.productID == id && $0.value.slot == slot } }
        return (done.count, plan.count)
    }

    /// Every dose survives grouping, including extras and products since removed from the list.
    public func doses(_ kind: ProductKind) -> [DoseRow] {
        var logged = entries.filter { $0.value.kind == kind }
        var rows: [DoseRow] = []
        for product in products where product.kind == kind {
            let doses = logged.filter { $0.value.productID == product.id }
            logged.removeAll { $0.value.productID == product.id }
            for slot in product.plannedSlots {
                let matches = doses.filter { $0.value.slot == slot }
                if matches.isEmpty { rows.append(DoseRow(product: product, slot: slot, entry: nil)) }
                rows += matches.map { DoseRow(product: product, slot: slot, entry: $0) }
            }
            for e in doses where !product.plannedSlots.contains(e.value.slot ?? "") {
                rows.append(DoseRow(product: product, slot: e.value.slot, entry: e))
            }
        }
        return rows + logged.map { DoseRow(product: nil, slot: $0.value.slot, entry: $0) }
    }
}
