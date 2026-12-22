import Foundation
import GRDB

extension ExtrasStore {
    /// Recent web records for screenshots and UI tests.
    public func seedWebDoses(_ doses: [WebDose]) throws {
        try db.write { try cacheWebDoses($0, doses) }
    }

    /// Made-up scale series (a slow drift down with daily noise) and its smoothed trend, like Soma sends.
    public func seedWeights(now: Date = Date(), calendar: Calendar = .current) throws {
        let f = DateFormatter()
        f.calendar = calendar; f.timeZone = calendar.timeZone; f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        var trend = 83.0
        var points: [WeightPoint] = []
        for back in stride(from: 89, through: 0, by: -1) where back % 7 != 3 {      // a few missed weigh-ins
            guard let day = calendar.date(byAdding: .day, value: -back, to: now) else { continue }
            let kg = ((83.0 - 0.045 * Double(89 - back) + [0.5, -0.3, 0.2, -0.6, 0.4, -0.1, 0.3][back % 7]) * 10).rounded() / 10
            trend = points.isEmpty ? kg : trend + 0.1 * (kg - trend)
            points.append(WeightPoint(day: f.string(from: day), kg: kg, trend: (trend * 100).rounded() / 100))
        }
        try db.write { try cacheWeights($0, WeightList(points: points)) }
        var days: [IntakeDay] = []
        for back in stride(from: 29, through: 0, by: -1) {
            guard let day = calendar.date(byAdding: .day, value: -back, to: now) else { continue }
            let kcal = 1900.0 + [120, -80, 200, -150, 60, 250, -30][back % 7]
            days.append(IntakeDay(day: f.string(from: day), kcal: kcal, protein: 118 + Double(back % 5) * 3, carbs: 210, fat: 62,
                                  complete: back > 0))
        }
        try db.write {
            try cacheIntake($0, IntakeList(days: days))
            try cacheExpenditure($0, ExpenditureField(value: Expenditure(kcal: 2140, days: 21, confidence: .ok)))
        }
    }

    /// Made-up medicine list and entries for screenshots and UI tests. Never real data.
    public func seedDemo(now: Date = Date(), calendar: Calendar = .current, extraMedicineSlot: Bool = false, coach: Bool = true) throws {
        let magnesiumSlots = extraMedicineSlot ? #"["morning", "evening"]"# : #"["evening"]"#
        let json = """
        [{"id": "0d6f1e2a-1b3c-4d5e-8f60-000000000001", "name": "Elvanse", "kind": "medicine", "amount": "30 mg", "as_needed": false, "slots": ["morning"]},
         {"id": "0d6f1e2a-1b3c-4d5e-8f60-000000000002", "name": "Sumatriptan", "kind": "medicine", "amount": "50 mg", "as_needed": true, "slots": []},
         {"id": "0d6f1e2a-1b3c-4d5e-8f60-000000000003", "name": "Vitamin D", "kind": "supplement", "amount": "25 mcg", "as_needed": false, "slots": ["morning"]},
         {"id": "0d6f1e2a-1b3c-4d5e-8f60-000000000004", "name": "Magnesium", "kind": "supplement", "amount": "300 mg", "as_needed": false, "slots": \(magnesiumSlots)}]
        """
        let products = try ExtrasCodec.dbDecoder.decode([HealthProduct].self, from: Data(json.utf8))
        try db.write { try cacheHealth($0, HealthReply(products: products, corrections: [])) }
        let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: now) ?? now
        try saveHealth(HealthEntry(product: products[2], slot: "morning", at: min(now, noon), status: .taken))
        var migraine = HealthEntry(type: .migraine, at: calendar.date(byAdding: .day, value: -3, to: noon) ?? noon)
        migraine.data.text = "Migraine"
        migraine.data.severity = 6
        try saveHealth(migraine)
        try seedWeights(now: now, calendar: calendar)
        if coach { try seedCoach(now: now, calendar: calendar) }
    }
}

extension ExtrasStore {
    /// A made-up coach reply: a check-in six days ago, the next one tomorrow. For screenshots and UI tests.
    public func seedCoach(now: Date = Date(), calendar: Calendar = .current) throws {
        let f = DateFormatter()
        f.calendar = calendar; f.timeZone = calendar.timeZone; f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        let last = calendar.date(byAdding: .day, value: -6, to: now) ?? now
        let next = calendar.date(byAdding: .day, value: 1, to: now) ?? now
        let weekday = (calendar.component(.weekday, from: next) + 5) % 7          // 0 = Monday
        let coach = Coach(
            goal: .init(type: .lose, kgPerWeek: -0.4, checkinWeekday: weekday, since: f.string(from: calendar.date(byAdding: .day, value: -27, to: now) ?? now)),
            expenditure: .init(kcal: 2300, days: 21, confidence: .ok),
            targets: .init(kcal: 1890, protein: 145, carbs: 186, fat: 63),
            lastCheckin: .init(day: f.string(from: last), kcalBefore: 1950, kcal: 1890, expenditure: 2300,
                               reason: "Expenditure fell 60 kcal; to keep losing 0.4 kg/week your target is now 1,890 kcal."),
            nextCheckin: f.string(from: next))
        try db.write { try cacheCoach($0, CoachField(value: coach)) }
    }
}
