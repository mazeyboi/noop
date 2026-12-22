import Foundation

/// A recent, read-only dose from Soma. It is never put in the phone's outbox.
public struct WebDose: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let productID: String
    public let name: String
    public let kind: ProductKind
    public let amount: String
    public let at: Date
    public let slot: String?

    public init(id: String, productID: String, name: String, kind: ProductKind, amount: String,
                at: Date, slot: String? = nil) {
        self.id = id
        self.productID = productID
        self.name = name
        self.kind = kind
        self.amount = amount
        self.at = at
        self.slot = slot
    }

    enum CodingKeys: String, CodingKey { case id, productID = "product_id", name, kind, amount, at, slot }

    var valid: Bool {
        healthID(id) && healthID(productID) && nonblank(name) && (slot == nil || nonblank(slot))
            && at.timeIntervalSince1970 >= 946684800
    }
}

public enum DoseState: Sendable {
    case open
    case phone(DisplayHealthEntry)
    case web(WebDose)
    case review
}

extension HealthDay {
    /// Include web doses with no usable slot in every affected slot's review.
    public func webDoseReview(productID: String, slot: String?) -> [WebDose] {
        let slots = products.first { $0.id == productID }?.plannedSlots ?? []
        return webDoses.filter { dose in
            guard dose.productID == productID else { return false }
            guard let known = dose.slot, slots.contains(known) else { return true }
            return known == slot
        }
    }

    public func doseState(productID: String, slot: String?) -> DoseState {
        let phone = entries.last { $0.value.productID == productID && $0.value.slot == slot }
        let candidates = webDoseReview(productID: productID, slot: slot)
        guard !candidates.isEmpty else {
            // Repeat doses as needed are allowed until there is a web record to review.
            if slot != nil, let phone { return .phone(phone) }
            return .open
        }
        // The current server omits slot even for an extra dose. Slot and time cannot
        // be inferred from each other, even on a plan with only one slot.
        guard candidates.count == 1, let web = candidates.first, let slot, web.slot == slot,
              phone == nil else { return .review }
        return .web(web)
    }
}
