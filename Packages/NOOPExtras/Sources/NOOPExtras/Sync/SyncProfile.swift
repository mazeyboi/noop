import Foundation

/// The owner's body profile as Soma wants it. Read from NOOP's ProfileStore keys in UserDefaults
/// (the package can't import the app). Never carries weight: the scale is the weight source.
struct SyncProfile: Encodable, Equatable {
    var heightCm: Double
    var birthYear: Int
    var sex: String?

    enum CodingKeys: String, CodingKey { case heightCm = "height_cm", birthYear = "birth_year", sex }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(heightCm, forKey: .heightCm)
        try c.encode(birthYear, forKey: .birthYear)
        try c.encode(sex, forKey: .sex) // encodes null for nil
    }

    /// nil (so the object is omitted) unless both height and birth date have been stored.
    static func current(_ d: UserDefaults = .standard) -> SyncProfile? {
        guard let h = d.object(forKey: "profile.heightCm") as? Double, h > 0,
              let dob = d.object(forKey: "profile.dateOfBirth") as? Date else { return nil }
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        let s = d.string(forKey: "profile.sex")
        return SyncProfile(heightCm: h, birthYear: cal.component(.year, from: dob),
                           sex: (s == "male" || s == "female") ? s : nil)
    }
}
