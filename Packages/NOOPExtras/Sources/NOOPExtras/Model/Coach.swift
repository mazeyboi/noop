import Foundation
import GRDB

/// What Soma's coach sends in the sync reply (`coach`, advertised by the "coach" feature). Soma computes all of it;
/// the phone shows it and keeps the last copy for offline. Every part is optional and a bad part is dropped alone.
public struct Coach: Codable, Equatable, Sendable {
    public struct Goal: Codable, Equatable, Sendable {
        public enum Kind: String, Codable, Sendable { case lose, maintain, gain, other }
        public var type: Kind
        /// Signed, after Soma's safety cap (negative = losing).
        public var kgPerWeek: Double?
        public var checkinWeekday: Int?          // 0 = Monday
        public var since: String?

        enum CodingKeys: String, CodingKey { case type, kgPerWeek = "kg_per_week", checkinWeekday = "checkin_weekday", since }

        public init(type: Kind, kgPerWeek: Double? = nil, checkinWeekday: Int? = nil, since: String? = nil) {
            self.type = type; self.kgPerWeek = kgPerWeek; self.checkinWeekday = checkinWeekday; self.since = since
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            type = Kind(rawValue: (try? c.decode(String.self, forKey: .type)) ?? "") ?? .other
            kgPerWeek = try? c.decodeIfPresent(Double.self, forKey: .kgPerWeek)
            checkinWeekday = try? c.decodeIfPresent(Int.self, forKey: .checkinWeekday)
            since = try? c.decodeIfPresent(String.self, forKey: .since)
        }

        static func oneDecimal(_ v: Double) -> String {
            let t = String(format: "%.1f", v)
            return t.hasSuffix(".0") ? String(t.dropLast(2)) : t
        }

        /// "Lose weight, about 0.4 kg a week", "Keep it steady". Soma's own words for the three goals.
        public var summary: String? {
            let rate = kgPerWeek.map { Self.oneDecimal(abs($0)) }
            switch type {
            case .lose: return "Lose weight" + (rate.map { ", about \($0) kg a week" } ?? "")
            case .gain: return "Gain weight" + (rate.map { ", about \($0) kg a week" } ?? "")
            case .maintain: return "Keep it steady"
            case .other: return nil
            }
        }
    }

    public struct Expenditure: Codable, Equatable, Sendable {
        public enum Confidence: String, Codable, Sendable {
            case estimate, low, ok
            public init(from decoder: Decoder) throws {
                self = Confidence(rawValue: (try? decoder.singleValueContainer().decode(String.self)) ?? "") ?? .low
            }
        }
        public var kcal: Double
        public var days: Int
        public var confidence: Confidence
        public var excludedDays: Int?

        enum CodingKeys: String, CodingKey { case kcal, days, confidence, excludedDays = "excluded_days" }

        public init(kcal: Double, days: Int, confidence: Confidence, excludedDays: Int? = nil) {
            self.kcal = kcal; self.days = days; self.confidence = confidence; self.excludedDays = excludedDays
        }

        /// The honest caption under the number: how much to trust it.
        public var caption: String {
            switch confidence {
            case .estimate: return "Estimate, settles after 2 weeks"
            case .low: return "Still settling, \(days) days of food so far"
            case .ok: return "From \(days) days of food"
            }
        }
    }

    public struct Targets: Codable, Equatable, Sendable {
        public var kcal: Double
        public var protein: Double
        public var carbs: Double
        public var fat: Double
        public init(kcal: Double, protein: Double, carbs: Double, fat: Double) {
            self.kcal = kcal; self.protein = protein; self.carbs = carbs; self.fat = fat
        }
        var valid: Bool { (500...10_000).contains(kcal) && [protein, carbs, fat].allSatisfy { (0...2_000).contains($0) } }

        /// The same numbers as the phone's own daily targets.
        public var asTargets: NOOPExtras.Targets { NOOPExtras.Targets(kcal: kcal, proteinG: protein, carbsG: carbs, fatG: fat) }
    }

    public struct CheckIn: Codable, Equatable, Sendable {
        public var day: String
        public var kcalBefore: Double?
        public var kcal: Double
        public var expenditure: Double?
        public var reason: String

        enum CodingKeys: String, CodingKey { case day, kcalBefore = "kcal_before", kcal, expenditure, reason }

        public init(day: String, kcalBefore: Double?, kcal: Double, expenditure: Double?, reason: String) {
            self.day = day; self.kcalBefore = kcalBefore; self.kcal = kcal; self.expenditure = expenditure; self.reason = reason
        }

        /// A check-in is written once and never changes, so this names it for "seen".
        public var key: String { "\(day)|\(Int(kcalBefore ?? 0))|\(Int(kcal))" }
        var valid: Bool { WeightPoint.date(day) != nil && (500...10_000).contains(kcal) }
    }

    public var goal: Goal?
    public var expenditure: Expenditure?
    public var targets: Targets?
    public var lastCheckin: CheckIn?
    public var nextCheckin: String?

    enum CodingKeys: String, CodingKey { case goal, expenditure, targets, lastCheckin = "last_checkin", nextCheckin = "next_checkin" }

    public init(goal: Goal? = nil, expenditure: Expenditure? = nil, targets: Targets? = nil, lastCheckin: CheckIn? = nil,
                nextCheckin: String? = nil) {
        self.goal = goal; self.expenditure = expenditure; self.targets = targets
        self.lastCheckin = lastCheckin; self.nextCheckin = nextCheckin
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        goal = try? c.decodeIfPresent(Goal.self, forKey: .goal)
        expenditure = (try? c.decodeIfPresent(Expenditure.self, forKey: .expenditure)).flatMap {
            (500...10_000).contains($0.kcal) ? $0 : nil
        }
        targets = (try? c.decodeIfPresent(Targets.self, forKey: .targets)).flatMap { $0.valid ? $0 : nil }
        lastCheckin = (try? c.decodeIfPresent(CheckIn.self, forKey: .lastCheckin)).flatMap { $0.valid ? $0 : nil }
        nextCheckin = (try? c.decodeIfPresent(String.self, forKey: .nextCheckin)).flatMap { WeightPoint.date($0) == nil ? nil : $0 }
    }

    /// The next check-in (midnight UTC of its calendar day), or nil.
    public var nextCheckinDay: Date? { nextCheckin.flatMap(WeightPoint.date) }

    /// Short weekday of the next check-in, from its date, else from the goal ("Mon").
    public var checkinWeekdayName: String? {
        let names = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
        if let d = nextCheckinDay {
            var c = Calendar(identifier: .gregorian)
            c.timeZone = TimeZone(identifier: "UTC")!
            return names[(c.component(.weekday, from: d) + 5) % 7]
        }
        if let w = goal?.checkinWeekday, names.indices.contains(w) { return names[w] }
        return nil
    }
}

/// A present `coach` key: an object replaces the cache, null clears it. Anything else throws and the
/// caller treats that as "key missing", so a bad reply never wipes the last good copy.
struct CoachField: Codable, Equatable, Sendable {
    var value: Coach?

    init(value: Coach?) { self.value = value }

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { value = nil; return }
        value = try c.decode(Coach.self)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        if let value { try c.encode(value) } else { try c.encodeNil() }
    }
}

extension ExtrasStore {
    static let coachKey = "serverCoach"
    static let coachSeenKey = "coachSeenCheckin"

    /// The last coach object Soma sent; works offline.
    public func coach() throws -> Coach? {
        guard let json = try kv(Self.coachKey), !json.isEmpty else { return nil }
        return try? ExtrasCodec.dbDecoder.decode(Coach.self, from: Data(json.utf8))
    }

    func cacheCoach(_ db: Database, _ field: CoachField?) throws {
        guard let field else { return }
        let json = try field.value.map { String(decoding: try ExtrasCodec.dbEncoder.encode($0), as: UTF8.self) } ?? ""
        try db.execute(sql: "INSERT OR REPLACE INTO kv (key, value) VALUES (?, ?)", arguments: [Self.coachKey, json])
    }

    /// The check-in the owner last acknowledged ("Got it"), by `CheckIn.key`.
    public func seenCheckin() throws -> String? { try kv(Self.coachSeenKey) }

    public func markCheckinSeen(_ checkin: Coach.CheckIn) throws { try setKV(Self.coachSeenKey, checkin.key) }
}
