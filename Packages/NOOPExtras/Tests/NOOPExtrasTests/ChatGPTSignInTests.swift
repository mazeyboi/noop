import XCTest
@testable import NOOPExtras

final class ChatGPTSignInTests: XCTestCase {
    private func query(of url: URL) -> [String: String] {
        var out: [String: String] = [:]
        for item in URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [] {
            out[item.name] = item.value
        }
        return out
    }

    private func jwt(_ claims: [String: Any]) -> String {
        let payload = try! JSONSerialization.data(withJSONObject: claims)
        return "eyJhbGciOiJSUzI1NiJ9." + ChatGPTSignIn.base64URL(payload) + ".sig"
    }

    // MARK: Authorize URL

    func testFirstSignInRegistersWithTheDocumentedParameters() {
        let attempt = ChatGPTSignIn.newAttempt(port: 1455, issuedClientID: nil)
        let q = query(of: ChatGPTSignIn.authorizeURL(for: attempt, hostID: "urn:uuid:abc"))
        XCTAssertEqual(q["client_id"], "dynamic_agent_client")
        XCTAssertEqual(q["agent_name_hint"], "NOOP")
        XCTAssertEqual(q["ext_agent_host_id"], "urn:uuid:abc")
        XCTAssertEqual(q["redirect_uri"], "http://127.0.0.1:1455/auth/callback")
        XCTAssertEqual(q["scope"], "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct")
        XCTAssertEqual(q["resource"], "https://api.openai.com/v1")
        XCTAssertEqual(q["response_type"], "code")
        XCTAssertEqual(q["code_challenge_method"], "S256")
        XCTAssertEqual(q["code_challenge"], ChatGPTSignIn.codeChallenge(for: attempt.verifier))
        XCTAssertEqual(q["state"], attempt.state)
        XCTAssertEqual(q["nonce"], attempt.nonce)
        XCTAssertNil(q["id_token_hint"])
    }

    func testReturningSignInUsesTheIssuedIDAndNoNameHint() {
        let attempt = ChatGPTSignIn.newAttempt(port: 50000, issuedClientID: "oaiapp_123")
        let q = query(of: ChatGPTSignIn.authorizeURL(for: attempt, hostID: "h", idTokenHint: "tok", loginHint: "a@b.c"))
        XCTAssertEqual(q["client_id"], "oaiapp_123")
        XCTAssertNil(q["agent_name_hint"])
        XCTAssertEqual(q["id_token_hint"], "tok")
        XCTAssertEqual(q["login_hint"], "a@b.c")
        XCTAssertEqual(q["redirect_uri"], "http://127.0.0.1:50000/auth/callback")
    }

    func testFormEncodingEncodesEverythingOutsideTheUnreservedSet() {
        XCTAssertEqual(ChatGPTSignIn.formEncode([("a b", "x:y/z?&=+ü")]), "a%20b=x%3Ay%2Fz%3F%26%3D%2B%C3%BC")
    }

    func testPKCEChallengeIsUnpaddedBase64URLOfSHA256() {
        // Expected value from `openssl dgst -sha256 -binary | openssl base64`, made URL-safe and unpadded.
        XCTAssertEqual(ChatGPTSignIn.codeChallenge(for: "dBjftJeZ4CVP-mJ92K9iCN-Qtk4kBEcbXRNrdGy8aMr"),
                       "KpAhJt8gfVsPv2-LsrDixJ_A7z9pXIIOHhlrftDlZL8")
    }

    func testAttemptsAreFresh() {
        let a = ChatGPTSignIn.newAttempt(port: 1, issuedClientID: nil)
        let b = ChatGPTSignIn.newAttempt(port: 1, issuedClientID: nil)
        XCTAssertNotEqual(a.state, b.state)
        XCTAssertNotEqual(a.verifier, b.verifier)
        XCTAssertGreaterThanOrEqual(a.verifier.count, 43)
    }

    // MARK: Callback

    func testRegistrationCallbackNeedsTheIssuedClient() {
        let attempt = ChatGPTSignIn.newAttempt(port: 1, issuedClientID: nil)
        XCTAssertEqual(ChatGPTSignIn.callbackOutcome(query: ["state": attempt.state, "code": "c", "client_id": "oaiapp_9"],
                                                     attempt: attempt), .code("c", clientID: "oaiapp_9"))
        XCTAssertEqual(ChatGPTSignIn.callbackOutcome(query: ["state": attempt.state, "code": "c"], attempt: attempt),
                       .failed(.noClientID), "a registration without an issued id is incomplete")
        XCTAssertEqual(ChatGPTSignIn.callbackOutcome(query: ["state": attempt.state], attempt: attempt), .failed(.noCode))
    }

    func testCallbackChecksStateBeforeAnythingElse() {
        let attempt = ChatGPTSignIn.newAttempt(port: 1, issuedClientID: nil)
        XCTAssertEqual(ChatGPTSignIn.callbackOutcome(query: ["state": "other", "error": "access_denied"],
                                                     attempt: attempt), .failed(.stateMismatch),
                       "a foreign state must not be trusted")
        XCTAssertEqual(ChatGPTSignIn.callbackOutcome(query: ["state": attempt.state, "error": "access_denied"],
                                                     attempt: attempt), .denied)
    }

    func testReturningCallbackRejectsADifferentClient() {
        let attempt = ChatGPTSignIn.newAttempt(port: 1, issuedClientID: "oaiapp_1")
        XCTAssertEqual(ChatGPTSignIn.callbackOutcome(query: ["state": attempt.state, "code": "c"], attempt: attempt),
                       .code("c", clientID: "oaiapp_1"))
        XCTAssertEqual(ChatGPTSignIn.callbackOutcome(
            query: ["state": attempt.state, "code": "c", "client_id": "oaiapp_2"], attempt: attempt),
            .failed(.clientMismatch), "a swapped client id must be rejected")
    }

    /// The token answers that cannot become a sign-in are named, so the app can word them in the wearer's language.
    func testUnusableTokenAnswersAreNamed() {
        func outcome(_ json: String) -> ChatGPTSignIn.TokenFailure? {
            if case .failure(let failure) = ChatGPTSignIn.credential(fromTokenResponse: Data(json.utf8), clientID: "c",
                                                                     nonce: nil, previous: nil, now: Date()) {
                return failure
            }
            return nil
        }
        XCTAssertEqual(outcome("not json"), .unreadable)
        XCTAssertEqual(outcome(#"{"refresh_token":"r"}"#), .noAccessToken)
        XCTAssertEqual(outcome(#"{"access_token":"a"}"#), .noRefreshToken)
    }

    func testCallbackQueryOnlyForTheCallbackPath() {
        XCTAssertEqual(ChatGPTSignIn.callbackQuery(fromRequestTarget: "/auth/callback?code=a%2Bb&state=s"),
                       ["code": "a+b", "state": "s"])
        XCTAssertNil(ChatGPTSignIn.callbackQuery(fromRequestTarget: "/favicon.ico"))
        XCTAssertNil(ChatGPTSignIn.callbackQuery(fromRequestTarget: "/callback?code=a"))
    }

    // MARK: Tokens

    func testCodeExchangeBodyCarriesTheAttempt() {
        let attempt = ChatGPTSignIn.newAttempt(port: 1455, issuedClientID: nil)
        let body = String(data: ChatGPTSignIn.codeExchangeBody(code: "xyz", attempt: attempt, clientID: "oaiapp_1"),
                          encoding: .utf8)!
        XCTAssertTrue(body.contains("grant_type=authorization_code"))
        XCTAssertTrue(body.contains("client_id=oaiapp_1"))
        XCTAssertTrue(body.contains("code_verifier=\(attempt.verifier)"))
        XCTAssertTrue(body.contains("redirect_uri=http%3A%2F%2F127.0.0.1%3A1455%2Fauth%2Fcallback"))
        XCTAssertTrue(body.contains("resource=https%3A%2F%2Fapi.openai.com%2Fv1"))
        XCTAssertFalse(body.contains("dynamic_agent_client"))
    }

    func testRefreshBodyKeepsTheGrant() {
        let cred = ChatGPTSignIn.Credential(clientID: "oaiapp_1", accessToken: "a", refreshToken: "r1", idToken: "i",
                                            expiresAt: Date(), email: nil, name: nil)
        let body = String(data: ChatGPTSignIn.refreshBody(cred), encoding: .utf8)!
        XCTAssertEqual(body, "grant_type=refresh_token&client_id=oaiapp_1&refresh_token=r1&resource=https%3A%2F%2Fapi.openai.com%2Fv1")
    }

    func testTokenResponseBecomesACredential() throws {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let id = jwt(["iss": "https://auth.openai.com", "aud": ["oaiapp_1"], "nonce": "n1", "email": "w@x.y"])
        let data = try JSONSerialization.data(withJSONObject: [
            "access_token": "acc", "refresh_token": "ref", "id_token": id, "expires_in": 3600,
            "scope": "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct",
        ])
        let result = ChatGPTSignIn.credential(fromTokenResponse: data, clientID: "oaiapp_1", nonce: "n1",
                                              previous: nil, now: now)
        let cred = try result.get()
        XCTAssertEqual(cred.accessToken, "acc")
        XCTAssertEqual(cred.refreshToken, "ref")
        XCTAssertEqual(cred.email, "w@x.y")
        XCTAssertEqual(cred.expiresAt, now.addingTimeInterval(3600))
        XCTAssertEqual(ChatGPTSignIn.Credential.from(json: cred.json), cred)
    }

    func testWrongNonceOrAudienceIsRefused() throws {
        let bad = try JSONSerialization.data(withJSONObject: [
            "access_token": "a", "refresh_token": "r", "id_token": jwt(["aud": "oaiapp_1", "nonce": "other"]),
            "expires_in": 3600,
        ])
        XCTAssertEqual(ChatGPTSignIn.credential(fromTokenResponse: bad, clientID: "oaiapp_1", nonce: "n1",
                                                previous: nil, now: Date()), .failure(.badIDToken("nonce")))
        let foreign = try JSONSerialization.data(withJSONObject: [
            "access_token": "a", "refresh_token": "r", "id_token": jwt(["aud": "oaiapp_2", "nonce": "n1"]),
        ])
        XCTAssertEqual(ChatGPTSignIn.credential(fromTokenResponse: foreign, clientID: "oaiapp_1", nonce: "n1",
                                                previous: nil, now: Date()), .failure(.badIDToken("audience")))
    }

    func testMissingPlanScopeMeansPlanUseIsOff() throws {
        let data = try JSONSerialization.data(withJSONObject: [
            "access_token": "a", "refresh_token": "r", "scope": "openid profile email",
        ])
        XCTAssertEqual(ChatGPTSignIn.credential(fromTokenResponse: data, clientID: "c", nonce: nil, previous: nil,
                                                now: Date()), .failure(.planNotEnabled))
    }

    func testRefreshRotatesTheTokenAndKeepsTheAccount() throws {
        let previous = ChatGPTSignIn.Credential(clientID: "oaiapp_1", accessToken: "old", refreshToken: "r1",
                                                idToken: "i", expiresAt: Date(), email: "w@x.y", name: "W")
        let data = try JSONSerialization.data(withJSONObject: [
            "access_token": "new", "refresh_token": "r2", "expires_in": 3600,
        ])
        let cred = try ChatGPTSignIn.credential(fromTokenResponse: data, clientID: "oaiapp_1", nonce: nil,
                                                previous: previous, now: Date()).get()
        XCTAssertEqual(cred.refreshToken, "r2")
        XCTAssertEqual(cred.email, "w@x.y")
        XCTAssertEqual(cred.idToken, "i")
    }

    func testGoneGrantsAskForANewSignIn() throws {
        for code in ["invalid_grant", "refresh_token_expired", "refresh_token_reused"] {
            let data = try JSONSerialization.data(withJSONObject: ["error": code])
            XCTAssertEqual(ChatGPTSignIn.credential(fromTokenResponse: data, clientID: "c", nonce: nil, previous: nil,
                                                    now: Date()), .failure(.signInAgain))
        }
    }

    func testNeedsRefreshShortlyBeforeExpiry() {
        let now = Date()
        let cred = ChatGPTSignIn.Credential(clientID: "c", accessToken: "a", refreshToken: "r", idToken: "i",
                                            expiresAt: now.addingTimeInterval(60), email: nil, name: nil)
        XCTAssertTrue(cred.needsRefresh(now: now))
        XCTAssertFalse(cred.needsRefresh(now: now.addingTimeInterval(-3600)))
    }

    // MARK: Plan errors and models

    func testPlanRefusalsAreReadFromEveryErrorShape() {
        XCTAssertEqual(ChatGPTSignIn.planRefusal(in: Data(#"{"error":{"code":"subscription_sharing_usage_limit_exceeded"}}"#.utf8)),
                       .usageLimit)
        XCTAssertEqual(ChatGPTSignIn.planRefusal(in: Data(#"{"detail":"subscription_sharing_user_not_eligible"}"#.utf8)),
                       .notEligible)
        XCTAssertNil(ChatGPTSignIn.planRefusal(in: Data(#"{"error":{"code":"other"}}"#.utf8)))
    }

    func testModelListKeepsListedSlugs() {
        let data = Data(#"{"models":[{"slug":"gpt-a","visibility":"list"},{"slug":"gpt-hidden","visibility":"hide"},{"slug":"gpt-b"}]}"#.utf8)
        XCTAssertEqual(ChatGPTSignIn.modelSlugs(fromModelsResponse: data), ["gpt-a", "gpt-b"])
    }

    func testAutoPicksTheNewestMiniThenNanoThenTheNewestGeneral() {
        XCTAssertEqual(ChatGPTSignIn.cheapestChatModel(in: ["gpt-6.2", "gpt-5.4-mini", "gpt-6-mini", "gpt-6-nano", "gpt-6.2-pro"]), "gpt-6-mini")
        XCTAssertEqual(ChatGPTSignIn.cheapestChatModel(in: ["gpt-6.2", "gpt-6-nano", "gpt-5.1-codex-mini"]), "gpt-6-nano")
        XCTAssertEqual(ChatGPTSignIn.cheapestChatModel(in: ["gpt-5", "gpt-6.2"]), "gpt-6.2")
        XCTAssertNil(ChatGPTSignIn.cheapestChatModel(in: []))
    }

    func testTheNewestGeneralModelIsRecommended() {
        XCTAssertEqual(ChatGPTSignIn.recommendedChatModel(in: ["gpt-5.1-codex", "gpt-5", "gpt-5.2", "gpt-5.2-pro", "gpt-5.3-mini",
                                                               "gpt-oss-120b"]), "gpt-5.2")
        XCTAssertEqual(ChatGPTSignIn.recommendedChatModel(in: ["gpt-5.9", "gpt-5.10"]), "gpt-5.10")
        XCTAssertEqual(ChatGPTSignIn.recommendedChatModel(in: ["gpt-5.2", "gpt-6.2-sol", "gpt-6.2-other"]), "gpt-6.2-sol")
        XCTAssertEqual(ChatGPTSignIn.recommendedChatModel(in: ["gpt-5.1-codex"]), "gpt-5.1-codex")
        XCTAssertNil(ChatGPTSignIn.recommendedChatModel(in: []))
    }
}
