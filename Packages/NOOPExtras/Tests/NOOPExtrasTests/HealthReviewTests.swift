import XCTest
@testable import NOOPExtras

final class HealthReviewTests: XCTestCase {
    func testReviewIncludesAcknowledgedConflictsAndRejectedDeletionsAcrossDays() throws {
        let store = try ExtrasStore(db: ExtrasDatabase.inMemory())
        let oldDay = Date(timeIntervalSince1970: 1_700_000_000)
        var migraine = HealthEntry(type: .migraine, at: oldDay)
        migraine.data.severity = 5
        migraine.data.text = "Sample"
        let original = try store.saveHealth(migraine)
        let fix = HealthCorrection(id: original.id, fix: ["severity": .number(7), "conflict": .bool(true)])
        try store.acceptHealth(HealthReply(products: [], corrections: [fix]), sent: [original])

        var note = HealthEntry(type: .note, at: oldDay.addingTimeInterval(-86_400))
        note.data.text = "Sample note"
        let savedNote = try store.saveHealth(note)
        let deletedNote = try store.saveHealth(savedNote, deleted: true)
        try store.rejectHealth(deletedNote, version: 3)

        let review = try store.healthReviewEntries()
        XCTAssertEqual(review.map(\.id), [deletedNote.id, original.id])
        XCTAssertTrue(review[0].entry.source.deleted)
        XCTAssertEqual(review[0].entry.rejectedVersion, 3)
        XCTAssertEqual(review[1].entry.source.data.severity, 5)
        XCTAssertEqual(review[1].entry.value.severity, 7)
    }
}
