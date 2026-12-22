import Foundation
import XCTest
@testable import NOOPExtras

final class ConnectionTests: XCTestCase {
    let ok = FakeTransport.Reply.http(200, Data(#"{"device":"sample"}"#.utf8))
    let denied = FakeTransport.Reply.http(401, Data())
    let secrets = MemorySecretStore()

    func check(_ replies: [FakeTransport.Reply], expected: SomaConnection.Result,
               saved: String?, requests: Int = 1) async {
        let transport = FakeTransport(replies)
        let result = await SomaConnection.connect("new", base: SyncConfig.defaultBaseURL,
                                                  secrets: secrets, transport: transport)
        XCTAssertEqual(result, expected)
        XCTAssertTrue(secrets.get(SyncConfig.tokenKey) == saved)
        XCTAssertEqual(transport.requests.count, requests)
        XCTAssertTrue(transport.requests.allSatisfy { $0.url?.path == "/api/v1/whoami" && $0.httpBody == nil })
    }

    func testFirstContactAndRepeat() async {
        await check([denied], expected: .denied, saved: nil)
        await check([.http(200, Data())], expected: .failed, saved: nil)
        await check([ok], expected: .connected, saved: "new")
        await check([ok], expected: .existing, saved: "new")
    }

    func testKeepWorkingSetupAndRecoverOnlyAfterRejection() async {
        secrets.set(SyncConfig.tokenKey, "old")
        await check([ok], expected: .existing, saved: "old")
        await check([.error(URLError(.timedOut))], expected: .offline, saved: "old")
        await check([denied, denied], expected: .denied, saved: "old", requests: 2)
        await check([denied, ok], expected: .connected, saved: "new", requests: 2)
    }

    func testCancelledAttemptDoesNotSave() async {
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            await check([ok], expected: .cancelled, saved: nil, requests: 0)
        }
        await task.value
    }

    func testCancellationDuringRequestKeepsPreviousCredential() async {
        secrets.set(SyncConfig.tokenKey, "old")
        let transport = FakeTransport()
        transport.handler = { [ok] _ in
            withUnsafeCurrentTask { $0?.cancel() }
            return ok
        }
        let result = await Task {
            await SomaConnection.connect("new", base: SyncConfig.defaultBaseURL,
                                         secrets: secrets, transport: transport)
        }.value
        XCTAssertEqual(result, .cancelled)
        XCTAssertTrue(secrets.get(SyncConfig.tokenKey) == "old")
        XCTAssertEqual(transport.requests.count, 1)
    }

    func testCancellationImmediatelyBeforeSavingKeepsPreviousCredential() async {
        let secrets = CancelBeforeSave()
        secrets.set(SyncConfig.tokenKey, "old")
        let result = await Task {
            await SomaConnection.connect("new", base: SyncConfig.defaultBaseURL,
                                         secrets: secrets, transport: FakeTransport([denied, ok]))
        }.value
        XCTAssertEqual(result, .cancelled)
        XCTAssertTrue(secrets.get(SyncConfig.tokenKey) == "old")
    }
}

/// Cancels when the operation reads the previous value again, just before it would write the new one.
private final class CancelBeforeSave: SecretStore, @unchecked Sendable {
    private let store = MemorySecretStore()
    private let lock = NSLock()
    private var reads = 0

    func get(_ key: String) -> String? {
        lock.withLock {
            reads += 1
            if reads == 2 { withUnsafeCurrentTask { $0?.cancel() } }
            return store.get(key)
        }
    }

    func set(_ key: String, _ value: String?) { store.set(key, value) }
}
