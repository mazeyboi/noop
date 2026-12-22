import Foundation
import GRDB

/// One day of what was eaten, as Soma counts it. Today is never `complete`.
public struct IntakeDay: Codable, Equatable, Sendable, Identifiable {
    public var day: String
    public var kcal: Double
    public var protein: Double
    public var carbs: Double
    public var fat: Double
    public var complete: Bool
    public var id: String { day }
    public init(day: String, kcal: Double, protein: Double, carbs: Double, fat: Double, complete: Bool) {
        self.day = day; self.kcal = kcal; self.protein = protein; self.carbs = carbs; self.fat = fat; self.complete = complete
    }

    var valid: Bool {
        WeightPoint(day: day, kcal: 0).valid && (0...20_000).contains(kcal)
            && [protein, carbs, fat].allSatisfy { (0...2_000).contains($0) }
    }
}

public struct Expenditure: Codable, Equatable, Sendable {
    public enum Confidence: String, Codable, Sendable { case low, ok }
    public var kcal: Double
    public var days: Int
    public var confidence: Confidence
    public init(kcal: Double, days: Int, confidence: Confidence) { self.kcal = kcal; self.days = days; self.confidence = confidence }

    var valid: Bool { (500...10_000).contains(kcal) && (0...400).contains(days) }
}

/// Lenient list like `WeightList`: a non-list is "missing", bad rows are dropped.
struct IntakeList: Codable, Equatable, Sendable {
    var days: [IntakeDay]?

    init(days: [IntakeDay]?) { self.days = days }

    private struct Row: Decodable {
        let day: IntakeDay?
        init(from decoder: Decoder) throws { day = try? IntakeDay(from: decoder) }
    }

    init(from decoder: Decoder) throws {
        guard let rows = try? decoder.singleValueContainer().decode([Row].self) else { days = nil; return }
        var seen = Set<String>()
        days = rows.compactMap(\.day).filter { $0.valid && seen.insert($0.day).inserted }.sorted { $0.day < $1.day }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(days ?? [])
    }
}

/// A present `expenditure` key: a value replaces the cache, null clears it. Anything unusable throws,
/// and the caller treats that as "key missing".
struct ExpenditureField: Codable, Equatable, Sendable {
    var value: Expenditure?

    init(value: Expenditure?) { self.value = value }

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { value = nil; return }
        let e = try c.decode(Expenditure.self)
        guard e.valid else { throw SyncError.invalidResponse }
        value = e
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        if let value { try c.encode(value) } else { try c.encodeNil() }
    }
}

/// The last seven days up to the latest complete one, complete days only.
public struct IntakeSummary: Equatable, Sendable {
    public var days: Int
    public var avgKcal: Double
    public var avgProtein: Double

    public init?(days all: [IntakeDay]) {
        let complete = all.filter(\.complete).sorted { $0.day < $1.day }
        guard let last = complete.last, let lastDate = WeightPoint.date(last.day) else { return nil }
        let cut = lastDate.addingTimeInterval(-6 * 86_400)
        let week = complete.filter { (WeightPoint.date($0.day) ?? .distantPast) >= cut }
        guard week.count >= 3 else { return nil }
        days = week.count
        avgKcal = week.map(\.kcal).reduce(0, +) / Double(week.count)
        avgProtein = week.map(\.protein).reduce(0, +) / Double(week.count)
    }
}

extension ExtrasStore {
    static let intakeKey = "serverIntake"
    static let expenditureKey = "serverExpenditure"

    public func intake() throws -> [IntakeDay] {
        guard let json = try kv(Self.intakeKey),
              let days = try? ExtrasCodec.dbDecoder.decode([IntakeDay].self, from: Data(json.utf8)) else { return [] }
        return days
    }

    public func expenditure() throws -> Expenditure? {
        guard let json = try kv(Self.expenditureKey), !json.isEmpty else { return nil }
        return try? ExtrasCodec.dbDecoder.decode(Expenditure.self, from: Data(json.utf8))
    }

    func cacheIntake(_ db: Database, _ list: IntakeList?) throws {
        guard let days = list?.days else { return }
        let json = String(decoding: try ExtrasCodec.dbEncoder.encode(days), as: UTF8.self)
        try db.execute(sql: "INSERT OR REPLACE INTO kv (key, value) VALUES (?, ?)", arguments: [Self.intakeKey, json])
    }

    func cacheExpenditure(_ db: Database, _ field: ExpenditureField?) throws {
        guard let field else { return }
        let json = try field.value.map { String(decoding: try ExtrasCodec.dbEncoder.encode($0), as: UTF8.self) } ?? ""
        try db.execute(sql: "INSERT OR REPLACE INTO kv (key, value) VALUES (?, ?)", arguments: [Self.expenditureKey, json])
    }
}
