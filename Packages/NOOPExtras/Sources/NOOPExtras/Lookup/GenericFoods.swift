import Foundation

/// The bundled generic-foods lists, searched offline: Frida 5.5 (Danish, CC-BY 4.0) first, USDA SR Legacy (public domain) as fallback.
public final class GenericFoods: @unchecked Sendable {
    public static let shared = GenericFoods()
    public static let attribution = "Frida, DTU Fødevareinstituttet (CC-BY 4.0), frida.fooddata.dk. "
        + "Fallback: U.S. Department of Agriculture, Agricultural Research Service. "
        + "FoodData Central (SR Legacy, 2018), fdc.nal.usda.gov. Public domain."

    private struct Row: Decodable {
        var n: String
        var k, p, c, f, fi, s, sa, ca, al, sg: Double?
        var sn: String?
    }

    private struct FridaRow: Decodable {
        var i: Int
        var n: String
        var e: String?
        var k, p, c, f, fi, s, sa, ca, al: Double?
    }

    private struct Indexed { let food: Food; let words: [Substring]; let names: [String] }

    private lazy var frida: [Indexed] = loadFrida()
    private lazy var usda: [Indexed] = load()
    private let lock = NSLock()

    public var count: Int { lock.withLock { frida.count + usda.count } }

    private static func rows<T: Decodable>(_ file: String, _ type: [T].Type) -> [T] {
        guard let url = Bundle.module.url(forResource: file, withExtension: "json"),
              let data = try? Data(contentsOf: url), let rows = try? JSONDecoder().decode(type, from: data) else { return [] }
        return rows
    }

    private func loadFrida() -> [Indexed] {
        Self.rows("frida_foods", [FridaRow].self).map { r in
            let food = Food(id: "frida-\(r.i)", name: Self.tidy(r.e ?? r.n), source: .generic,   // the app is English; Danish still matches
                            per100: Nutrients(kcal: r.k ?? 0, proteinG: r.p ?? 0, carbsG: r.c ?? 0, fatG: r.f ?? 0,
                                              fiberG: r.fi ?? 0, sugarG: r.s ?? 0, saltG: r.sa ?? 0,
                                              caffeineMg: r.ca ?? 0, alcoholG: r.al ?? 0),
                            updatedAt: Date(timeIntervalSince1970: 0))
            let words = Self.words(r.n) + Self.words(r.e ?? "")   // Danish and English names both match
            return Indexed(food: food, words: words, names: [r.n] + (r.e.map { [$0] } ?? []))
        }
    }

    private func load() -> [Indexed] {
        return Self.rows("generic_foods", [Row].self).map { r in
            let food = Food(id: "usda-\(Self.stableId(r.n))", name: Self.tidy(r.n), source: .generic,
                            per100: Nutrients(kcal: r.k ?? 0, proteinG: r.p ?? 0, carbsG: r.c ?? 0, fatG: r.f ?? 0,
                                              fiberG: r.fi ?? 0, sugarG: r.s ?? 0, saltG: r.sa ?? 0,
                                              caffeineMg: r.ca ?? 0, alcoholG: r.al ?? 0),
                            servingG: r.sg, servingName: r.sn, updatedAt: Date(timeIntervalSince1970: 0))
            let words = Self.words(r.n)
            return Indexed(food: food, words: words, names: [r.n])
        }
    }

    static func words(_ s: String) -> [Substring] {
        s.lowercased().split { !$0.isLetter && !$0.isNumber }
    }

    /// FNV-1a over UTF-8: the same food always gets the same id, on every install.
    static func stableId(_ s: String) -> String {
        var h: UInt64 = 0xcbf29ce484222325
        for b in s.utf8 { h ^= UInt64(b); h = h &* 0x100000001b3 }
        return String(h, radix: 16)
    }

    public func food(id: String) -> Food? { lock.withLock { (frida + usda).first { $0.food.id == id }?.food } }

    // MARK: common foods

    /// One line of `common_foods.txt`: a table food under the name people use, with a household portion.
    private struct Common { let food: Food; let name: [String]; let aliases: [[String]]; let words: [String] }

    private lazy var common: [Common] = {
        let byID = Dictionary((frida + usda).map { ($0.food.id, $0.food) }, uniquingKeysWith: { a, _ in a })
        return Self.commonLines().compactMap { p in
            let ref = p[1].dropFirst(2)
            guard var food = byID[p[1].hasPrefix("f:") ? "frida-\(ref)" : "usda-\(Self.stableId(String(ref)))"] else { return nil }
            food.name = p[0]; food.servingName = p[2]; food.servingG = Double(p[3])
            let name = FoodRanking.stems(p[0]), aliases = p[4].split(separator: ",").map { FoodRanking.stems(String($0)) }
            return Common(food: food, name: name, aliases: aliases, words: name + aliases.flatMap { $0 })
        }
    }()

    static func commonLines() -> [[String]] {
        guard let url = Bundle.module.url(forResource: "common_foods", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").filter { !$0.hasPrefix("#") }
            .map { $0.split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) } }
            .filter { $0.count == 5 }
    }

    /// Everyday foods first, in the order of the file; then the full tables.
    public struct Hits: Sendable {
        public var common: [Food] = []
        public var more: [Food] = []
        public init() {}
        init(common: [Food], more: [Food]) { self.common = common; self.more = more }
    }

    /// 0 = the whole name or another word for it, 1 = starts with it, 2 = is starting to be typed, 3 = a later word.
    private static func closeness(_ q: [String], _ c: Common) -> Int? {
        let names = [c.name] + c.aliases
        if names.contains(q) { return 0 }
        if names.contains(where: { $0.starts(with: q) }) { return 1 }
        guard let last = q.last else { return nil }
        if names.contains(where: { n in
            n.count >= q.count && Array(n.prefix(q.count - 1)) == Array(q.dropLast()) && n[q.count - 1].hasPrefix(last)
        }) { return 2 }
        return q.allSatisfy { w in c.words.contains { $0.hasPrefix(w) } } ? 3 : nil
    }

    /// One wrong, missing or extra letter in the start of a name: "bannana", "chiken". Short words are too easy to mistake.
    private static func isTypo(_ q: [String], _ c: Common) -> Bool {
        let typed = Array(q.joined(separator: " "))
        guard typed.count >= 4 else { return false }
        return ([c.name] + c.aliases).contains { name in
            let word = Array(name.joined(separator: " "))
            return (typed.count - 1...typed.count + 1).contains { n in n <= word.count && oneOff(typed, Array(word.prefix(n))) }
        }
    }

    private static func oneOff(_ a: [Character], _ b: [Character]) -> Bool {
        let start = zip(a, b).prefix { $0 == $1 }.count
        let end = zip(a.reversed(), b.reversed()).prefix { $0 == $1 }.count
        return max(a.count, b.count) - min(start + end, min(a.count, b.count)) <= 1
    }

    /// `logged` = lowercased names eaten before; they rank higher in the full tables.
    public func find(_ query: String, limit: Int = 30, logged: Set<String> = []) -> Hits {
        let q = FoodRanking.stems(query)
        guard !q.isEmpty else { return Hits() }
        return lock.withLock {
            var near = common.enumerated().compactMap { i, c in Self.closeness(q, c).map { (rank: $0, order: i, food: c.food) } }
                .sorted { ($0.rank, $0.order) < ($1.rank, $1.order) }.map(\.food).prefix(limit)
            if near.isEmpty { near = common.filter { Self.isTypo(q, $0) }.map(\.food).prefix(limit) }
            let shown = Set(near.map(\.id))
            let typed = Self.words(query)
            let rest = (frida + usda).filter { item in
                !shown.contains(item.food.id) && typed.allSatisfy { qw in item.words.contains { $0.hasPrefix(qw) } }
            }
            let ranked = FoodRanking.rank(rest.map { ($0.food, $0.names) }, query: query, logged: logged,
                                          bonus: { $0.id.hasPrefix("frida-") ? 30 : 0 })
            return Hits(common: Array(near), more: Array(ranked.prefix(max(0, limit - near.count))))
        }
    }

    /// The same, as one list.
    public func search(_ query: String, limit: Int = 30, logged: Set<String> = []) -> [Food] {
        let hits = find(query, limit: limit, logged: logged)
        return hits.common + hits.more
    }

    /// The everyday name and portion of a table food, if it has one.
    public func common(id: String) -> Food? { lock.withLock { common.first { $0.food.id == id }?.food } }

    /// Table names are written for researchers. The numbers and the id stay; only the noise goes.
    static func tidy(_ name: String) -> String {
        var s = name.replacingOccurrences(of: " (Includes foods for USDA's Food Distribution Program)", with: "")
            .replacingOccurrences(of: ", konventional (not organic)", with: "")
            .replacingOccurrences(of: ", average values", with: "")
        s = s.replacingOccurrences(of: #" ?% ?fidm\.?"#, with: "+", options: .regularExpression)   // "45 % fidm." is sold as "45+"
        return s
    }
}
