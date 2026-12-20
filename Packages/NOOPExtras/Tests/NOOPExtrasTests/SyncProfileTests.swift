import XCTest
@testable import NOOPExtras

final class SyncProfileTests: XCTestCase {
    private func defaults(_ set: [String: Any]) -> UserDefaults {
        let d = UserDefaults(suiteName: "SyncProfileTests-\(UUID().uuidString)")!
        for (k, v) in set { d.set(v, forKey: k) }
        return d
    }
    private func json(_ p: SyncProfile?) throws -> [String: Any] {
        let body = try SyncAPI.ingestBody(records: [], profile: p)
        return try JSONSerialization.jsonObject(with: body) as! [String: Any]
    }
    private let dob = Date(timeIntervalSince1970: 631_152_000 + 86_400 * 180) // mid 1990

    func testWithProfile() throws {
        let p = SyncProfile.current(defaults(["profile.heightCm": 180.5, "profile.dateOfBirth": dob, "profile.sex": "female"]))
        let o = try json(p)["profile"] as! [String: Any]
        XCTAssertEqual(o["height_cm"] as? Double, 180.5)
        XCTAssertEqual(o["birth_year"] as? Int, 1990)
        XCTAssertEqual(o["sex"] as? String, "female")
        XCTAssertEqual(Set(o.keys), ["height_cm", "birth_year", "sex"])
    }
    func testWithoutProfileOmitsObject() throws {
        XCTAssertNil(SyncProfile.current(defaults(["profile.heightCm": 180.0])))
        let def = Calendar.current.date(byAdding: .year, value: -30, to: Date())!
        XCTAssertNil(SyncProfile.current(defaults(["profile.dateOfBirth": def])))
        XCTAssertNil(try json(nil)["profile"])
    }
    func testEditedDobAloneSendsDefaultHeight() throws {
        let o = try json(SyncProfile.current(defaults(["profile.dateOfBirth": dob])))["profile"] as! [String: Any]
        XCTAssertEqual(o["height_cm"] as? Double, 178)
        XCTAssertEqual(o["birth_year"] as? Int, 1990)
    }
    func testUntouchedSexIsMaleLikeNOOPShows() throws {
        // ProfileStore shows "male" and stores nothing until the picker is changed.
        let o = try json(SyncProfile.current(defaults(["profile.heightCm": 170.0, "profile.dateOfBirth": dob])))["profile"] as! [String: Any]
        XCTAssertEqual(o["sex"] as? String, "male")
    }
    func testUnknownSexIsNull() throws {
        let p = SyncProfile.current(defaults(["profile.heightCm": 170.0, "profile.dateOfBirth": dob, "profile.sex": "nonbinary"]))
        let o = try json(p)["profile"] as! [String: Any]
        XCTAssertTrue(o["sex"] is NSNull)
    }
}
