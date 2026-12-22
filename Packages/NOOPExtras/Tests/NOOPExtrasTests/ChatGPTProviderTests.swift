#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import NOOPExtras

/// The sign-in's storage and refresh, and a meal photo read on the person's own plan. Every answer is made up.
final class ChatGPTProviderTests: XCTestCase {
    let secrets = MemorySecretStore()
    let key = ProviderFactory.keyName(.chatgpt)

    func signedIn(expires: TimeInterval = 3600) {
        secrets.set(key, ChatGPTSignIn.Credential(clientID: "oaiapp_1", accessToken: "at-1", refreshToken: "rt-1", idToken: "id",
                                                  expiresAt: Date().addingTimeInterval(expires), email: "test@example.com",
                                                  name: nil).json)
    }

    func json(_ o: Any) -> Data { try! JSONSerialization.data(withJSONObject: o) }
    func sse(_ events: [[String: Any]]) -> Data {
        Data(events.map { "event: x\ndata: \(String(decoding: json($0), as: UTF8.self))\n\n" }.joined().utf8)
    }
    let mealJSON = #"{"items":[{"name":"Ris","search":"rice cooked","grams":100}],"confidence":"high","note":""}"#
    var answer: Data {
        let half = mealJSON.index(mealJSON.startIndex, offsetBy: 40)
        return sse([["type": "response.output_text.delta", "delta": String(mealJSON[..<half])],
                    ["type": "response.output_text.delta", "delta": String(mealJSON[half...])],
                    ["type": "response.completed", "response": [:] as [String: Any]]])
    }
    let models = ["models": [["slug": "gpt-6-mini", "visibility": "list"], ["slug": "gpt-6.2", "visibility": "list"]]]

    func provider(_ t: FakeTransport, model: String = "auto") -> ChatGPTProvider {
        ChatGPTProvider(auth: ChatGPTAuth(secrets: secrets, transport: t), model: model, transport: t)
    }

    func test_photo_goes_to_the_responses_api_on_the_plan() async throws {
        signedIn()
        let t = FakeTransport([.http(200, json(models)), .http(200, answer)])
        let est = try await provider(t).estimate(sampleRequest())
        XCTAssertEqual(est.items.map(\.name), ["Ris"])
        XCTAssertEqual(est.items.map(\.grams), [100])
        XCTAssertEqual(est.items.map(\.search), ["rice cooked"])
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(est), as: UTF8.self).contains("kcal"))
        XCTAssertEqual(t.requests[1].url?.absoluteString, "https://api.openai.com/v1/responses")
        XCTAssertEqual(t.requests[1].value(forHTTPHeaderField: "Authorization"), "Bearer at-1")
        let body = t.body(1)
        XCTAssertEqual(body["model"] as? String, "gpt-6-mini")
        XCTAssertEqual(body["store"] as? Bool, false)
        XCTAssertEqual(body["stream"] as? Bool, true)
        XCTAssertEqual(body["instructions"] as? String, EstimatePrompt.system)
        XCTAssertEqual(body.path("text", "format", "type") as? String, "json_schema")
        XCTAssertNil(body.path("text", "format", "schema", "properties", "items", "items", "properties", "kcal"))
        XCTAssertEqual(body.path("input", 0, "role") as? String, "user")
        XCTAssertEqual(body.path("input", 0, "content", 1, "image_url") as? String,
                       "data:image/jpeg;base64,\(sampleJPEG.base64EncodedString())")
        for banned in ["temperature", "max_output_tokens", "metadata", "user"] { XCTAssertNil(body[banned], banned) }
    }

    func test_a_chosen_model_is_used_and_the_list_is_offered() async throws {
        signedIn()
        let t = FakeTransport([.http(200, json(models)), .http(200, answer)])
        let auth = ChatGPTAuth(secrets: secrets, transport: t)
        let listed = try await auth.availableModels()
        XCTAssertEqual(listed, ["gpt-6-mini", "gpt-6.2"])
        let p = ChatGPTProvider(auth: auth, model: "gpt-6.2", transport: t)
        _ = try await p.estimate(sampleRequest())
        XCTAssertEqual(t.body(1)["model"] as? String, "gpt-6.2")
    }

    func test_model_list_is_asked_for_once() async throws {
        signedIn()
        let t = FakeTransport([.http(200, json(models)), .http(200, answer), .http(200, answer)])
        let p = provider(t)
        _ = try await p.estimate(sampleRequest())
        _ = try await p.estimate(sampleRequest())
        XCTAssertEqual(t.requests.count, 3)
    }

    func test_old_token_is_refreshed_once_and_the_new_one_kept() async throws {
        signedIn(expires: -10)
        let fresh: [String: Any] = ["access_token": "at-2", "refresh_token": "rt-2", "expires_in": 3600,
                                    "scope": ChatGPTSignIn.scope]
        let t = FakeTransport()
        t.handler = { [self] r in r.url == ChatGPTSignIn.tokenEndpoint ? .http(200, json(fresh)) : .http(200, answer) }
        let p = provider(t, model: "gpt-6.2")
        async let a = p.estimate(sampleRequest())
        async let b = p.estimate(sampleRequest())
        _ = try await (a, b)
        XCTAssertEqual(t.requests.filter { $0.url == ChatGPTSignIn.tokenEndpoint }.count, 1)
        let kept = try XCTUnwrap(secrets.get(key).flatMap(ChatGPTSignIn.Credential.from(json:)))
        XCTAssertEqual(kept.refreshToken, "rt-2")
        XCTAssertEqual(kept.accountLabel, "test@example.com")
    }

    func test_ended_sign_in_is_forgotten_and_says_so() async {
        signedIn(expires: -10)
        let t = FakeTransport([.http(400, json(["error": "invalid_grant"]))])
        await assertThrows(.signInAgain) { try await provider(t, model: "m").estimate(sampleRequest()) }
        XCTAssertNil(secrets.get(key))
    }

    func test_offline_refresh_keeps_the_sign_in() async {
        signedIn(expires: -10)
        let t = FakeTransport([.error(URLError(.notConnectedToInternet))])
        await assertThrows(.offline) { try await provider(t, model: "m").estimate(sampleRequest()) }
        XCTAssertNotNil(secrets.get(key))
    }

    func test_plan_answers_have_their_own_words() async {
        signedIn()
        func refusal(_ code: String) -> Data { json(["error": ["code": code, "message": "x"]]) }
        for (status, code, expected) in [
            (429, "subscription_sharing_usage_limit_exceeded", ProviderError.planLimit),
            (403, "subscription_sharing_user_not_eligible", .planNotAllowed),
            (503, "subscription_sharing_usage_unavailable", .server(503)),
        ] {
            let t = FakeTransport([.http(status, refusal(code))])
            await assertThrows(expected) { try await provider(t, model: "m").estimate(sampleRequest()) }
        }
        XCTAssertTrue(ProviderError.planLimit.isRetryable)
        XCTAssertFalse(ProviderError.planNotAllowed.isRetryable)
        let t = FakeTransport([.http(200, sse([["type": "response.failed", "response":
            ["error": ["code": "subscription_sharing_usage_limit_exceeded", "message": "x"]]]]))])
        await assertThrows(.planLimit) { try await provider(t, model: "m").estimate(sampleRequest()) }
    }

    func test_cut_off_answer_is_not_taken_for_a_whole_one() async {
        signedIn()
        let cut = sse([["type": "response.output_text.delta", "delta": mealJSON]])
        let t = FakeTransport([.http(200, cut)])
        await assertThrows(.malformed("the reply was cut off")) { try await provider(t, model: "m").estimate(sampleRequest()) }
    }

    func test_sign_in_from_button_to_stored_account() async throws {
        let t = FakeTransport()
        let auth = ChatGPTAuth(secrets: secrets, transport: t)
        let url = await auth.begin(port: 1455)
        var q: [String: String] = [:]
        for i in URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems! { q[i.name] = i.value }
        let claims = ChatGPTSignIn.base64URL(json(["iss": ChatGPTSignIn.issuer, "aud": "oaiapp_9", "nonce": q["nonce"]!,
                                                   "email": "test@example.com"]))
        t.replies = [.http(200, json(["access_token": "at", "refresh_token": "rt", "id_token": "h.\(claims).s",
                                      "expires_in": 3600, "scope": ChatGPTSignIn.scope]))]
        let target = "/auth/callback?code=c&client_id=oaiapp_9&state=\(q["state"]!)"
        let outcome = await auth.finish(requestTarget: target)
        XCTAssertEqual(outcome, .signedIn("test@example.com"))
        XCTAssertEqual(auth.account, "test@example.com")
        let again = await auth.finish(requestTarget: target)
        XCTAssertNotEqual(again, .signedIn("test@example.com"), "a callback works once")

        // The next sign-in reuses the app id and this phone's id, as OpenAI asks.
        t.replies = [.http(200, Data())]
        await auth.signOut()
        XCTAssertNil(auth.account)
        let second = await auth.begin(port: 1455).absoluteString
        XCTAssertTrue(second.contains("client_id=oaiapp_9"))
        XCTAssertTrue(second.contains(ChatGPTSignIn.formEncode([("ext_agent_host_id", q["ext_agent_host_id"]!)])))
    }

    func test_factory_needs_a_sign_in_not_a_key() {
        let t = FakeTransport()
        let auth = ChatGPTAuth(secrets: secrets, transport: t)
        let s = ProviderSettings(kind: .chatgpt, model: "auto", baseURL: nil)
        XCTAssertNil(ProviderFactory.make(settings: s, secrets: secrets, transport: t, chatGPT: auth))
        signedIn()
        XCTAssertEqual(ProviderFactory.make(settings: s, secrets: secrets, transport: t, chatGPT: auth)?.kind, .chatgpt)
    }
}
