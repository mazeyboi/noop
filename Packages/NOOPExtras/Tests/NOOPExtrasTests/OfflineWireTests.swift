import Foundation
import XCTest
@testable import NOOPExtras

/// 20 entries made away from home reach a real Soma exactly once. Started by tools/soma-offline-e2e.py; skipped otherwise.
final class OfflineWireTests: XCTestCase {
    func test_twenty_entries_made_offline_arrive_exactly_once() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let port = env["SOMA_PORT"], let token = env["SOMA_TOKEN"] else { throw XCTSkip("no Soma server") }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("offline-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try ExtrasStore(db: ExtrasDatabase.inMemory())
        let photos = try PhotoStore(directory: dir, store: store)
        func engine(_ port: String) -> SyncEngine {
            let config = SyncConfig(baseURL: URL(string: "http://127.0.0.1:\(port)/api/v1")!, token: token)
            return SyncEngine(store: store, api: SyncAPI(config: config, transport: URLSessionTransport.ephemeral()), photos: photos)
        }

        let secrets = MemorySecretStore()
        let result = await SomaConnection.connect(token, base: engine(port).api!.config.baseURL,
                                                  secrets: secrets, transport: URLSessionTransport.ephemeral())
        XCTAssertEqual(result, .connected)
        var report = await engine(port).syncAll(force: true)              // at home once: the medicine list arrives
        XCTAssertNil(report.healthError)
        let medicine = try XCTUnwrap(store.healthDay(on: Date()).products.first)

        let sampleText = "Read in the park after lunch."
        for i in 0..<20 {                                                  // away: nothing answers on port 9
            let at = Date().addingTimeInterval(Double(-i * 60))
            switch i % 3 {
            case 0: try store.saveHealth(HealthEntry(product: medicine, slot: nil, at: at, status: .taken))
            case 1:
                var note = HealthEntry(type: .note, at: at)
                note.data.text = i == 1 ? sampleText : "note \(i)"
                try store.saveHealth(note)
            default:
                var migraine = HealthEntry(type: .migraine, at: Calendar.current.date(byAdding: .day, value: -i, to: at)!)
                migraine.data.text = "Migraine"
                migraine.data.severity = 5
                try store.saveHealth(migraine)
            }
            report = await engine("9").syncAll(force: true)
            XCTAssertTrue(report.error != nil || report.healthError != nil, "entry \(i) was sent with no server")
        }
        let pending = try store.dirtyHealth()
        XCTAssertEqual(pending.count, 20)
        let sample = try XCTUnwrap(pending.first { $0.data.text == sampleText })

        report = await engine(port).syncAll(force: true)                  // home again
        XCTAssertNil(report.healthError)
        XCTAssertEqual(report.healthSent, 20)
        XCTAssertEqual(try store.dirtyHealth().count, 0)
        report = await engine(port).syncAll(force: true)                  // and once more: nothing new
        XCTAssertEqual(report.healthSent, 0)
        let api = try XCTUnwrap(engine(port).api)
        _ = try await api.syncHealth([sample])                            // replay the identical note
    }
}
