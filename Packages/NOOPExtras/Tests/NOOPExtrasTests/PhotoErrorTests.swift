#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import NOOPExtras

/// The photo flow never hides why it failed: each class of error has its own words, action and raw detail.
final class PhotoErrorTests: XCTestCase {
    let secrets = MemorySecretStore()

    func signedIn() {
        secrets.set(ProviderFactory.keyName(.chatgpt),
                    ChatGPTSignIn.Credential(clientID: "c", accessToken: "at", refreshToken: "rt", idToken: "id",
                                             expiresAt: Date().addingTimeInterval(3600), email: "t@example.com", name: nil).json)
    }
    func json(_ o: Any) -> Data { try! JSONSerialization.data(withJSONObject: o) }
    func sse(_ e: [String: Any]) -> Data { Data("data: \(String(decoding: json(e), as: UTF8.self))\n\n".utf8) }

    /// What a photo request to ChatGPT throws for a scripted answer.
    func fail(_ reply: FakeTransport.Reply) async -> ProviderError? {
        signedIn()
        let t = FakeTransport([reply])
        let p = ChatGPTProvider(auth: ChatGPTAuth(secrets: secrets, transport: t), model: "m", transport: t)
        do { _ = try await p.estimate(sampleRequest()); return nil } catch { return error as? ProviderError }
    }

    func test_every_class_has_words_and_the_right_action() {
        let all: [(ProviderError, retry: Bool, signIn: Bool, says: String)] = [
            (.offline, true, false, "No internet"),
            (.timeout, true, false, "took too long"),
            (.rateLimited, true, false, "rate limiting"),
            (.server(502), true, false, "problem (502)"),
            (.auth(403), false, true, "refused the photo (HTTP 403)"),
            (.badRequest("HTTP 400: bad"), false, false, "refused the photo: HTTP 400: bad"),
            (.tooLarge, false, false, "too large"),
            (.network("URLError -1200"), true, false, "Couldn't reach ChatGPT"),
            (.signInAgain, false, true, "Sign in again"),
            (.planLimit, true, false, "limit is used up"),
            (.planNotAllowed, false, false, "can't be used in other apps"),
            (.refused("No food found in the photo."), false, false, "No food found"),
            (.malformed("cut off"), true, false, "couldn't be read"),
        ]
        for (err, retry, signIn, says) in all {
            XCTAssertEqual(err.isRetryable, retry, "\(err)")
            XCTAssertTrue(err.message.contains(says), "\(err): \(err.message)")
            XCTAssertFalse(err.message.localizedCaseInsensitiveContains("connection"), "\(err) must not blame the connection")
            var e = FoodEntry.new(at: Date(), meal: .snack, method: .photo_ai, status: .pending)
            e.error = err.stored
            XCTAssertEqual(e.errorText, err.message)
            XCTAssertEqual(e.errorDetail, err.detail)
            XCTAssertEqual(e.errorNeedsSignIn, signIn, "\(err)")
        }
        XCTAssertEqual(ProviderError.server(502).detail, "HTTP 502")
        XCTAssertEqual(ProviderError.auth(403).detail, "HTTP 403")
    }

    func test_transport_errors_are_not_all_offline() async {
        let offline = await fail(.error(URLError(.notConnectedToInternet)))
        XCTAssertEqual(offline, .offline)
        let slow = await fail(.error(URLError(.timedOut)))
        XCTAssertEqual(slow, .timeout)
        let tls = await fail(.error(URLError(.secureConnectionFailed)))
        XCTAssertEqual(tls, .network("URLError \(URLError.secureConnectionFailed.rawValue)"))
        struct Odd: Error {}
        let odd = await fail(.error(Odd()))
        guard case .network(let why)? = odd else { return XCTFail("\(String(describing: odd))") }
        XCTAssertTrue(why.contains("Odd"))
    }

    func test_http_answers_keep_their_reason() async {
        let tooBig = await fail(.http(413, Data()))
        XCTAssertEqual(tooBig, .tooLarge)
        let unsupported = await fail(.http(400, json(["error": ["code": "subscription_sharing_unsupported_capability",
                                                              "param": "input_image", "message": "No images."]])))
        XCTAssertEqual(unsupported, .badRequest("HTTP 400: subscription_sharing_unsupported_capability (input_image): No images."))
        let forbidden = await fail(.http(403, json(["detail": "region not permitted"])))
        XCTAssertEqual(forbidden, .badRequest("HTTP 403: region not permitted"))
        let html = await fail(.http(404, Data("<html>Not found</html>".utf8)))
        XCTAssertEqual(html, .badRequest("HTTP 404: <html>Not found</html>"))
        let ended = await fail(.http(401, Data()))
        XCTAssertEqual(ended, .signInAgain)
        let busy = await fail(.http(429, Data()))
        XCTAssertEqual(busy, .rateLimited)
        let down = await fail(.http(502, Data()))
        XCTAssertEqual(down, .server(502))
    }

    func test_failures_inside_the_stream_keep_their_reason() async {
        let bad = await fail(.http(200, sse(["type": "response.failed", "response":
            ["error": ["code": "invalid_image_format", "message": "Unsupported image."]]])))
        XCTAssertEqual(bad, .badRequest("The answer failed: invalid_image_format: Unsupported image."))
        let transient = await fail(.http(200, sse(["type": "response.failed", "response": ["error": ["code": "server_error"]]])))
        XCTAssertEqual(transient, .server(500))
        let filtered = await fail(.http(200, sse(["type": "response.incomplete", "response":
            ["incomplete_details": ["reason": "content_filter"]]])))
        XCTAssertEqual(filtered, .refused("ChatGPT's content filter blocked this photo."))
        let cut = await fail(.http(200, sse(["type": "response.incomplete", "response":
            ["incomplete_details": ["reason": "max_output_tokens"]]])))
        XCTAssertEqual(cut, .malformed("incomplete: max_output_tokens"))
    }

    // MARK: the queue keeps the reason on the entry

    var store: ExtrasStore!, photos: PhotoStore!, tmp: URL!
    override func setUpWithError() throws {
        store = try ExtrasStore(db: ExtrasDatabase.inMemory())
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        photos = try PhotoStore(directory: tmp, store: store)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: tmp) }

    func pending() throws -> FoodEntry {
        var e = FoodEntry.new(at: Date(), meal: .snack, method: .photo_ai, status: .pending)
        e.photoId = try photos.save(jpeg: sampleJPEG)
        try store.save(e)
        return e
    }

    func test_a_refusal_keeps_its_reason_and_the_photo() async throws {
        let e = try pending()
        let q = EstimationQueue(store: store, photos: photos, provider: {
            StubProvider([.failure(.badRequest("HTTP 400: subscription_sharing_unsupported_capability (input_image)"))])
        })
        await q.runPending()
        let after = try XCTUnwrap(store.entry(id: e.id))
        XCTAssertEqual(after.status, .failed)
        XCTAssertTrue(after.errorText?.hasPrefix("ChatGPT refused the photo") == true)
        XCTAssertEqual(after.errorDetail, "HTTP 400: subscription_sharing_unsupported_capability (input_image)")
        XCTAssertNotNil(photos.data(id: try XCTUnwrap(after.photoId)), "the photo is never lost")
    }

    func test_an_unexpected_error_is_recorded_not_swallowed() async throws {
        struct Odd: Error {}
        final class Boom: FoodVisionProvider, @unchecked Sendable {
            let kind = ProviderKind.chatgpt, model = "m"
            func estimate(_ r: EstimateRequest) async throws -> FoodEstimate { throw Odd() }
            func reply(system: String, text: String, image: Data?, schema: ReplySchema) async throws -> String { "" }
        }
        let e = try pending()
        await EstimationQueue(store: store, photos: photos, provider: { Boom() }).runPending()
        let after = try XCTUnwrap(store.entry(id: e.id))
        XCTAssertEqual(after.errorText, ProviderError.network("").message)
        XCTAssertTrue(after.errorDetail?.contains("Odd") == true)
    }

    func test_an_unusable_estimate_is_recorded_not_swallowed() async throws {
        let e = try pending()
        let huge = FoodEstimate(items: [.init(name: "Rice", grams: 50_000, kcal: 0)], confidence: .low, note: "")
        await EstimationQueue(store: store, photos: photos, provider: { StubProvider([.success(huge)]) }).runPending()
        let after = try XCTUnwrap(store.entry(id: e.id))
        XCTAssertNotNil(after.error)
        XCTAssertEqual(after.attempts, 1)
    }

    func test_paused_retries_keep_the_reason() async throws {
        var e = try pending()
        e.attempts = EstimationQueue.maxAttempts - 1
        try store.save(e)
        await EstimationQueue(store: store, photos: photos, provider: { StubProvider([.failure(.server(502))]) }).runPending()
        let after = try XCTUnwrap(store.entry(id: e.id))
        XCTAssertTrue(after.errorText?.contains("problem (502)") == true)
        XCTAssertTrue(after.errorText?.contains("Automatic retries paused") == true)
        XCTAssertEqual(after.errorDetail, "HTTP 502")
    }
}
