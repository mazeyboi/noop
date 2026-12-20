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

    /// nil (omitted) unless the owner edited something: ProfileStore writes a default DOB (age 30) always
    /// but height (default 178) only once edited. Sent when height is stored or the DOB isn't the age-30 default.
    /// shortcut: a default DOB read after a birthday (age 31) looks edited, and an edited DOB of exactly 30 with no height is skipped.
    static func current(_ d: UserDefaults = .standard, now: Date = Date()) -> SyncProfile? {
        guard let dob = d.object(forKey: "profile.dateOfBirth") as? Date else { return nil }
        let storedH = d.object(forKey: "profile.heightCm") as? Double
        let age = Calendar(identifier: .gregorian).dateComponents([.year], from: dob, to: now).year ?? 30
        guard storedH != nil || age != 30 else { return nil }
        let h = storedH ?? 178
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        let s = d.string(forKey: "profile.sex") ?? "male" // ProfileStore's default: what NOOP shows until the picker is changed
        return SyncProfile(heightCm: h, birthYear: cal.component(.year, from: dob),
                           sex: (s == "male" || s == "female") ? s : nil)
    }
}
