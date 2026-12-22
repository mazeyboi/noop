import Foundation
import GRDB

/// One day of the scale series Soma sends back: the scale reading and the smoothed trend.
public struct WeightPoint: Codable, Equatable, Sendable, Identifiable {
    public var day: String      // YYYY-MM-DD, local day
    public var kg: Double
    public var trend: Double
    public var id: String { day }
    public init(day: String, kg: Double, trend: Double) { self.day = day; self.kg = kg; self.trend = trend }

    static let dayFormat = try! NSRegularExpression(pattern: #"^\d{4}-\d{2}-\d{2}$"#)

    /// Only for validating a day string.
    init(day: String, kcal: Double) { self.init(day: day, kg: 70, trend: 70) }

    var valid: Bool {
        day.count == 10 && Self.dayFormat.firstMatch(in: day, range: NSRange(day.startIndex..., in: day)) != nil
            && Self.date(day) != nil && (20...500).contains(kg) && (20...500).contains(trend)
    }

    static func date(_ day: String) -> Date? {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        let p = day.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3, let d = c.date(from: DateComponents(year: p[0], month: p[1], day: p[2])),
              c.dateComponents([.year, .month, .day], from: d).day == p[2] else { return nil }
        return d
    }
}

/// The `weights` field of a sync reply. A read-only cache must never fail the sync: a field that is
/// not a list yields nil (as if missing), and single bad rows are dropped.
struct WeightList: Codable, Equatable, Sendable {
    var points: [WeightPoint]?

    init(points: [WeightPoint]?) { self.points = points }

    private struct Row: Decodable {
        let point: WeightPoint?
        init(from decoder: Decoder) throws { point = try? WeightPoint(from: decoder) }
    }

    init(from decoder: Decoder) throws {
        guard let rows = try? decoder.singleValueContainer().decode([Row].self) else { points = nil; return }
        var seen = Set<String>()
        points = rows.compactMap(\.point).filter { $0.valid && seen.insert($0.day).inserted }
            .sorted { $0.day < $1.day }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(points ?? [])
    }
}

/// Latest trend and how it moved. Changes compare with the last point on or before that many days earlier.
public struct WeightSummary: Equatable, Sendable {
    public var latestDay: String
    public var latestKg: Double
    public var latestTrend: Double
    public var change7: Double?
    public var change30: Double?

    public init?(points: [WeightPoint]) {
        let sorted = points.sorted { $0.day < $1.day }
        guard let last = sorted.last, let lastDate = WeightPoint.date(last.day) else { return nil }
        latestDay = last.day; latestKg = last.kg; latestTrend = last.trend
        func change(_ days: Int) -> Double? {
            var c = Calendar(identifier: .gregorian)
            c.timeZone = TimeZone(identifier: "UTC")!
            guard let target = c.date(byAdding: .day, value: -days, to: lastDate) else { return nil }
            let f = DateFormatter()
            f.calendar = c; f.timeZone = c.timeZone; f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
            let cut = f.string(from: target)
            return sorted.last { $0.day <= cut }.map { last.trend - $0.trend }
        }
        change7 = change(7)
        change30 = change(30)
    }
}

extension ExtrasStore {
    static let weightsKey = "serverWeights"

    /// Soma's scale series (last 90 days), oldest first. Empty until Soma has sent one.
    public func weights() throws -> [WeightPoint] {
        guard let json = try kv(Self.weightsKey),
              let points = try? ExtrasCodec.dbDecoder.decode([WeightPoint].self, from: Data(json.utf8)) else { return [] }
        return points
    }

    public func weightSummary() throws -> WeightSummary? { WeightSummary(points: try weights()) }

    /// A missing or unusable field keeps the old cache; a list (even empty) replaces it.
    func cacheWeights(_ db: Database, _ list: WeightList?) throws {
        guard let points = list?.points else { return }
        let json = String(decoding: try ExtrasCodec.dbEncoder.encode(points), as: UTF8.self)
        try db.execute(sql: "INSERT OR REPLACE INTO kv (key, value) VALUES (?, ?)", arguments: [Self.weightsKey, json])
    }
}
