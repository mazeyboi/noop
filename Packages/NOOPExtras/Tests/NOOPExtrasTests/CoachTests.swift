import XCTest
@testable import NOOPExtras

final class CoachTests: XCTestCase {
    var store: ExtrasStore!

    override func setUpWithError() throws { store = try ExtrasStore(db: ExtrasDatabase.inMemory()) }

    /// The fixture's coach object on an otherwise valid reply (the fixture's own products are not store-valid).
    func fixtureReply() throws -> HealthReply {
        let o = try XCTUnwrap(JSONSerialization.jsonObject(with: fixture("sync_reply.json")) as? [String: Any])
        let coach = String(decoding: try JSONSerialization.data(withJSONObject: try XCTUnwrap(o["coach"])), as: UTF8.self)
        return try reply(#","coach":\#(coach)"#)
    }

    func reply(_ extra: String) throws -> HealthReply {
        let json = #"{"products":[],"corrections":[],"features":["coach"]\#(extra)}"#
        return try ExtrasCodec.wireDecoder.decode(HealthReply.self, from: Data(json.utf8))
    }

    func test_soma_fixture_coach_is_read_in_full() throws {
        let r = try ExtrasCodec.wireDecoder.decode(HealthReply.self, from: fixture("sync_reply.json"))
        let c = try XCTUnwrap(r.coach?.value)
        XCTAssertEqual(c.targets, Coach.Targets(kcal: 1890, protein: 145, carbs: 186, fat: 63))
        XCTAssertEqual(c.goal?.type, .lose)
        XCTAssertEqual(c.goal?.kgPerWeek, -0.4)
        XCTAssertEqual(c.goal?.summary, "Lose weight, about 0.4 kg a week")
        XCTAssertEqual(c.expenditure?.kcal, 2300)
        XCTAssertEqual(c.expenditure?.excludedDays, 1)
        XCTAssertEqual(c.lastCheckin?.kcalBefore, 1950)
        XCTAssertEqual(c.lastCheckin?.kcal, 1890)
        XCTAssertEqual(c.lastCheckin?.reason, "You now burn about 2 300 kcal (down 60). Target is now 1 890 kcal.")
        XCTAssertEqual(c.nextCheckin, "2026-12-21")
        XCTAssertEqual(c.checkinWeekdayName, "Mon")          // 21 Dec 2026 is a Monday
        XCTAssertEqual(c.targets?.asTargets.proteinG, 145)
    }

    func test_reply_without_coach_still_decodes_and_keeps_the_cache() throws {
        let old = try reply("")
        XCTAssertNil(old.coach)
        try store.acceptHealth(fixtureReply(), sent: [])
        try store.acceptHealth(old, sent: [])
        XCTAssertEqual(try store.coach()?.targets?.kcal, 1890)
    }

    func test_last_copy_survives_reopening_the_database() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("coach-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let first = try ExtrasStore(db: ExtrasDatabase.open(at: url))
        try first.acceptHealth(fixtureReply(), sent: [])
        let again = try ExtrasStore(db: ExtrasDatabase.open(at: url))
        let c = try XCTUnwrap(try again.coach())
        XCTAssertEqual(c.lastCheckin?.day, "2026-12-14")
        XCTAssertEqual(c.goal?.checkinWeekday, 0)
    }

    func test_null_clears_garbage_is_ignored_and_a_bad_part_is_dropped_alone() throws {
        try store.acceptHealth(reply(#","coach":{"goal":null,"targets":{"kcal":1900,"protein":140,"carbs":190,"fat":60}}"#), sent: [])
        XCTAssertEqual(try store.coach()?.targets?.kcal, 1900)
        XCTAssertNil(try store.coach()?.goal)
        try store.acceptHealth(reply(#","coach":"oops""#), sent: [])
        XCTAssertEqual(try store.coach()?.targets?.kcal, 1900)
        try store.acceptHealth(reply(#","coach":{"targets":{"kcal":"x"},"last_checkin":{"day":"nope","kcal":1},"next_checkin":"soon","goal":{"type":"lose","kg_per_week":-0.3}}"#), sent: [])
        let c = try XCTUnwrap(try store.coach())
        XCTAssertNil(c.targets)
        XCTAssertNil(c.lastCheckin)
        XCTAssertNil(c.nextCheckin)
        XCTAssertEqual(c.goal?.kgPerWeek, -0.3)
        try store.acceptHealth(reply(#","coach":null"#), sent: [])
        XCTAssertNil(try store.coach())
    }

    func test_new_check_in_is_unseen_until_marked_and_seen_is_per_check_in() throws {
        let c = try XCTUnwrap(try ExtrasCodec.wireDecoder.decode(HealthReply.self, from: fixture("sync_reply.json")).coach?.value)
        let checkin = try XCTUnwrap(c.lastCheckin)
        XCTAssertNil(try store.seenCheckin())
        try store.markCheckinSeen(checkin)
        XCTAssertEqual(try store.seenCheckin(), checkin.key)
        let next = Coach.CheckIn(day: "2026-12-21", kcalBefore: 1890, kcal: 1850, expenditure: 2280, reason: "x")
        XCTAssertNotEqual(try store.seenCheckin(), next.key)
    }

    func test_goal_words_and_confidence_captions() {
        XCTAssertEqual(Coach.Goal(type: .maintain).summary, "Keep it steady")
        XCTAssertEqual(Coach.Goal(type: .gain, kgPerWeek: 0.3).summary, "Gain weight, about 0.3 kg a week")
        XCTAssertNil(Coach.Goal(type: .other).summary)
        XCTAssertEqual(Coach.Expenditure(kcal: 2200, days: 0, confidence: .estimate).caption, "Estimate, settles after 2 weeks")
        XCTAssertEqual(Coach.Expenditure(kcal: 2200, days: 12, confidence: .low).caption, "Still settling, 12 days of food so far")
        XCTAssertEqual(Coach.Expenditure(kcal: 2200, days: 24, confidence: .ok).caption, "From 24 days of food")
    }

    func test_restore_snapshot_carries_the_coach() throws {
        let json = #"{"foods":[],"meals":[],"targets":[],"food_entries":[],"photos":[],"coach":{"targets":{"kcal":2000,"protein":150,"carbs":200,"fat":65}}}"#
        let snap = try ExtrasCodec.wireDecoder.decode(RestoreSnapshot.self, from: Data(json.utf8))
        XCTAssertEqual(snap.coach?.value?.targets?.kcal, 2000)
    }

    func test_demo_seed_has_a_coach() throws {
        try store.seedDemo(now: Date())
        let c = try XCTUnwrap(try store.coach())
        XCTAssertNotNil(c.targets)
        XCTAssertNotNil(c.lastCheckin)
        XCTAssertNotNil(c.nextCheckinDay)
    }
}
