import Foundation

/// A time of day per slot ("morning" -> 8:00), set apart for medicine and supplements. A slot without a time is never reminded. Off until set.
public struct ReminderSettings: Codable, Equatable, Sendable {
    public static let kvKey = "reminders"
    /// Minutes after midnight, per slot name from Soma's lists.
    private var times: [String: Int]
    private var supplementTimes: [String: Int]

    public init(medicine: [String: Int] = [:], supplement: [String: Int] = [:]) { times = medicine; supplementTimes = supplement }

    /// Before the two were split, one time covered both.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        times = try c.decode([String: Int].self, forKey: .times)
        supplementTimes = try c.decodeIfPresent([String: Int].self, forKey: .supplementTimes) ?? times
    }

    public subscript(kind: ProductKind) -> [String: Int] {
        get { kind == .medicine ? times : supplementTimes }
        set { if kind == .medicine { times = newValue } else { supplementTimes = newValue } }
    }

    /// The set time, or a usual one for the slot's name.
    public func minutes(for slot: String, _ kind: ProductKind) -> Int { self[kind][slot] ?? Self.usualMinutes(slot) }

    public static func usualMinutes(_ slot: String) -> Int {
        switch slot.lowercased() {
        case "morning": 8 * 60
        case "noon", "lunch", "midday": 12 * 60
        case "afternoon": 15 * 60
        case "evening": 20 * 60
        case "night", "bedtime": 22 * 60
        default: 9 * 60
        }
    }
}

/// What one "Log dose" tap (NFC tag, Action button) does for a product today.
public enum DoseShortcut: Equatable, Sendable {
    case slot(String)                // log this planned dose
    case asNeeded                    // as-needed: every tap is a dose
    case alreadyDone(Date?)          // the dose for this time of day has an entry: log nothing
    case review                       // check Soma's records on Today before adding a dose
    case unknown                     // not on the list

    public static func decide(productID: String, day: HealthDay, now: Date, settings: ReminderSettings = .init(),
                              calendar: Calendar = .current) -> DoseShortcut {
        guard let p = day.products.first(where: { $0.id == productID }) else { return .unknown }
        if p.asNeeded {
            return day.webDoseReview(productID: p.id, slot: nil).isEmpty ? .asNeeded : .review
        }
        let c = calendar.dateComponents([.hour, .minute], from: now)
        let nowMin = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        // The tap belongs to the slot nearest now, open or not: a second tap at 8:00 must not log the evening dose.
        guard let slot = p.plannedSlots.min(by: { abs(settings.minutes(for: $0, p.kind) - nowMin) < abs(settings.minutes(for: $1, p.kind) - nowMin) })
        else { return .unknown }
        switch day.doseState(productID: p.id, slot: slot) {
        case .open: return .slot(slot)
        case .phone(let entry): return .alreadyDone(entry.value.at)
        case .web(let dose): return .alreadyDone(dose.at)
        case .review: return .review
        }
    }
}

/// One notification: the medicine, or the supplements, of a slot on one day, naming the doses still open.
public struct Reminder: Equatable, Sendable {
    public let id: String
    public let kind: ProductKind
    public let slot: String
    public let fireAt: Date
    public let productIDs: [String]
    public let names: [String]
}

public enum ReminderPlan {
    /// Today: only doses without an entry, and only if the time hasn't passed. Later days: the whole slot.
    /// Re-run after every change; the result replaces what was scheduled before.
    public static func schedule(now: Date, today: HealthDay, settings: ReminderSettings,
                                calendar: Calendar = .current, days: Int = 14) -> [Reminder] {
        let start = calendar.startOfDay(for: now)
        var out: [Reminder] = []
        for offset in 0..<days {
            guard let day = calendar.date(byAdding: .day, value: offset, to: start) else { continue }
            let times = [ProductKind.medicine, .supplement].flatMap { kind in settings[kind].map { (kind: kind, slot: $0.key, minutes: $0.value) } }
            for (kind, slot, minutes) in times.sorted(by: { ($0.minutes, $0.kind.rawValue, $0.slot) < ($1.minutes, $1.kind.rawValue, $1.slot) }) {
                guard let fire = calendar.date(byAdding: .minute, value: minutes, to: day), fire > now else { continue }
                let due = today.products.filter { p in
                    guard p.kind == kind, p.plannedSlots.contains(slot) else { return false }
                    if offset > 0 { return true }
                    if case .open = today.doseState(productID: p.id, slot: slot) { return true }
                    return false
                }
                guard !due.isEmpty else { continue }
                let comps = calendar.dateComponents([.year, .month, .day], from: day)
                out.append(Reminder(id: "dose-\(kind.rawValue)-\(slot)-\(comps.year!)-\(comps.month!)-\(comps.day!)", kind: kind, slot: slot, fireAt: fire,
                                    productIDs: due.map(\.id), names: due.map(\.name)))
            }
        }
        return out
    }
}
