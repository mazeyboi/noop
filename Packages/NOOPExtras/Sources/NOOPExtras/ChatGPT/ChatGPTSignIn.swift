import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

/// Sign in with ChatGPT, the open-source path: meal photos are read on the person's own ChatGPT plan, no API key.
///
/// Copied from NOOP Forge (DX23876/noop_forge, StrandCore, PolyForm Noncommercial 1.0.0), without the parts only
/// its coach uses. OpenAI documents the flow at developers.openai.com/siwc/token-sharing-open-source/sign-in.
/// The browser returns to a loopback listener on `127.0.0.1`, there is no client secret, and everything here is pure:
/// storage and network live in `ChatGPTAuth`.
public enum ChatGPTSignIn {
    public static let authorizeEndpoint = URL(string: "https://auth.openai.com/api/accounts/authorize")!
    public static let tokenEndpoint = URL(string: "https://auth.openai.com/api/accounts/oauth/token")!
    public static let revokeEndpoint = URL(string: "https://auth.openai.com/api/accounts/oauth/revoke")!
    public static let responsesEndpoint = URL(string: "https://api.openai.com/v1/responses")!
    public static let modelsEndpoint = URL(string: "https://api.openai.com/v1/models")!
    public static let issuer = "https://auth.openai.com"
    public static let resource = "https://api.openai.com/v1"
    /// Identity scopes plus the three that let the app spend the plan.
    public static let scope = "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct"
    /// The scope that has to come back for plan usage to be on; the others alone mean identity only.
    public static let planScope = "chatgpt.tokens.use.direct"
    /// The registration entry point. Never saved as the client id.
    public static let dynamicClientID = "dynamic_agent_client"
    /// The app's name as OpenAI shows it on the consent screen and in the ChatGPT usage settings. Used
    /// consistently across installations, on first registrations only.
    public static let agentName = "NOOP"
    public static let callbackPath = "/auth/callback"
    /// Where the person sets this app's weekly cap. OpenAI's guidelines name the link "Manage usage".
    public static let usageSettingsURL = URL(string: "https://chatgpt.com/settings/usage")!

    // MARK: - One attempt

    /// What one sign-in attempt has to remember until its callback arrives.
    public struct Attempt: Equatable, Sendable {
        public let state: String
        public let nonce: String
        public let verifier: String
        public let redirectURI: String
        /// The client id sent: `dynamic_agent_client` on a first registration, else the issued id.
        public let clientID: String
        public var isRegistration: Bool { clientID == ChatGPTSignIn.dynamicClientID }

        public init(state: String, nonce: String, verifier: String, redirectURI: String, clientID: String) {
            self.state = state; self.nonce = nonce; self.verifier = verifier
            self.redirectURI = redirectURI; self.clientID = clientID
        }
    }

    /// A fresh attempt on the loopback `port`. `issuedClientID` is the one a previous registration returned for this
    /// installation, nil before the first sign-in.
    public static func newAttempt(port: Int, issuedClientID: String?) -> Attempt {
        Attempt(state: randomToken(bytes: 24), nonce: randomToken(bytes: 24), verifier: randomToken(bytes: 48),
                redirectURI: redirectURI(port: port), clientID: issuedClientID ?? dynamicClientID)
    }

    /// The loopback callback. Only the port may vary between sign-ins, and the docs forbid `localhost` here.
    public static func redirectURI(port: Int) -> String { "http://127.0.0.1:\(port)\(callbackPath)" }

    /// The URL the system browser opens for `attempt`. `hostID` is this installation's `ext_agent_host_id`.
    /// `idTokenHint` and `loginHint` pre-select the account on a returning sign-in.
    public static func authorizeURL(for attempt: Attempt, hostID: String, idTokenHint: String? = nil,
                                    loginHint: String? = nil) -> URL {
        var items: [(String, String)] = [
            ("response_type", "code"),
            ("client_id", attempt.clientID),
        ]
        if attempt.isRegistration { items.append(("agent_name_hint", agentName)) }
        items += [
            ("ext_agent_host_id", hostID),
            ("redirect_uri", attempt.redirectURI),
            ("scope", scope),
            ("resource", resource),
            ("state", attempt.state),
            ("nonce", attempt.nonce),
            ("code_challenge", codeChallenge(for: attempt.verifier)),
            ("code_challenge_method", "S256"),
        ]
        if !attempt.isRegistration {
            if let idTokenHint, !idTokenHint.isEmpty { items.append(("id_token_hint", idTokenHint)) }
            if let loginHint, !loginHint.isEmpty { items.append(("login_hint", loginHint)) }
        }
        return URL(string: authorizeEndpoint.absoluteString + "?" + formEncode(items))!
    }

    // MARK: - Callback

    public enum CallbackOutcome: Equatable, Sendable {
        /// A code to exchange, with the client id to exchange it under.
        case code(String, clientID: String)
        /// The wearer said no, or plan use is not allowed for their account.
        case denied
        /// Anything else. The app words it (`ChatGPTSignInWording` in the shared coach), so it reads in the
        /// person's language on both platforms.
        case failed(CallbackFailure)
    }

    public enum CallbackFailure: Equatable, Sendable {
        /// The `state` did not match this attempt.
        case stateMismatch
        /// The answer carried no code.
        case noCode
        /// A new registration came back without the client id it issued.
        case noClientID
        /// A returning sign-in named a different client.
        case clientMismatch
        /// OpenAI's own error text or code, passed through as it came.
        case provider(String)
    }

    /// Reads the loopback request's query against the attempt it belongs to. `state` is checked before anything else
    /// is trusted, an error included.
    public static func callbackOutcome(query: [String: String], attempt: Attempt) -> CallbackOutcome {
        guard let state = query["state"], state == attempt.state else {
            return .failed(.stateMismatch)
        }
        if let error = query["error"] {
            return error == "access_denied" ? .denied : .failed(.provider(query["error_description"] ?? error))
        }
        guard let code = query["code"], !code.isEmpty else { return .failed(.noCode) }
        let returned = query["client_id"].flatMap { $0.isEmpty ? nil : $0 }
        if attempt.isRegistration {
            // A new registration names the client it issued. Without it the registration is incomplete.
            guard let issued = returned, issued != dynamicClientID else {
                return .failed(.noClientID)
            }
            return .code(code, clientID: issued)
        }
        // A returning sign-in may omit the id, but never swaps in a different one.
        if let returned, returned != attempt.clientID {
            return .failed(.clientMismatch)
        }
        return .code(code, clientID: attempt.clientID)
    }

    /// The query of a loopback request line's target, e.g. `/auth/callback?code=…&state=…`. Nil for another path.
    public static func callbackQuery(fromRequestTarget target: String) -> [String: String]? {
        guard let comps = URLComponents(string: "http://127.0.0.1" + target),
              comps.path == callbackPath else { return nil }
        var out: [String: String] = [:]
        for item in comps.queryItems ?? [] { out[item.name] = item.value ?? "" }
        return out
    }

    // MARK: - Token requests

    public static func codeExchangeBody(code: String, attempt: Attempt, clientID: String) -> Data {
        Data(formEncode([
            ("grant_type", "authorization_code"), ("client_id", clientID), ("code", code),
            ("code_verifier", attempt.verifier), ("redirect_uri", attempt.redirectURI), ("resource", resource),
        ]).utf8)
    }

    /// Without `scope`, so the grant stays as it was.
    public static func refreshBody(_ credential: Credential) -> Data {
        Data(formEncode([
            ("grant_type", "refresh_token"), ("client_id", credential.clientID),
            ("refresh_token", credential.refreshToken), ("resource", resource),
        ]).utf8)
    }

    public static func revokeBody(_ credential: Credential) -> Data {
        Data(formEncode([
            ("token", credential.refreshToken), ("token_type_hint", "refresh_token"),
            ("client_id", credential.clientID),
        ]).utf8)
    }

    // MARK: - Credential

    /// What a successful sign-in leaves behind. Kept in the platform's secret store as JSON, never in defaults.
    public struct Credential: Codable, Equatable, Sendable {
        public var clientID: String
        public var accessToken: String
        public var refreshToken: String
        public var idToken: String
        public var expiresAt: Date
        public var email: String?
        public var name: String?

        public init(clientID: String, accessToken: String, refreshToken: String, idToken: String, expiresAt: Date,
                    email: String?, name: String?) {
            self.clientID = clientID; self.accessToken = accessToken; self.refreshToken = refreshToken
            self.idToken = idToken; self.expiresAt = expiresAt; self.email = email; self.name = name
        }

        /// Refreshed a little early, so a request that starts now does not run into the hour's end.
        public func needsRefresh(now: Date) -> Bool { now.addingTimeInterval(120) >= expiresAt }

        /// The name shown under "Signed in as": the email when there is one.
        public var accountLabel: String { email ?? name ?? "ChatGPT" }

        public var json: String {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .secondsSince1970
            encoder.outputFormatting = .sortedKeys
            return (try? encoder.encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        }

        public static func from(json: String) -> Credential? {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .secondsSince1970
            return try? decoder.decode(Credential.self, from: Data(json.utf8))
        }
    }

    public enum TokenFailure: Error, Equatable, Sendable {
        /// The grant is gone (expired, reused or revoked): the person has to sign in again.
        case signInAgain
        /// Signed in, but the plan scope did not come back: plan use is off for this account or workspace.
        case planNotEnabled
        /// The ID token did not check out against this attempt.
        case badIDToken(String)
        /// The answer was not JSON.
        case unreadable
        /// The answer carried no access token.
        case noAccessToken
        /// The answer carried no refresh token, and none was kept from before.
        case noRefreshToken
        /// OpenAI's own error code, passed through as it came.
        case other(String)
    }

    /// Reads a token endpoint answer into a credential. `previous` carries over what a refresh answer may leave out
    /// (the ID token, the account). `nonce` is the attempt's, checked on a code exchange and nil on a refresh.
    public static func credential(fromTokenResponse data: Data, clientID: String, nonce: String?,
                                  previous: Credential?, now: Date) -> Result<Credential, TokenFailure> {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return .failure(.unreadable)
        }
        if let error = obj["error"] as? String { return .failure(tokenFailure(code: error)) }
        guard let access = obj["access_token"] as? String, !access.isEmpty else {
            return .failure(.noAccessToken)
        }
        if let granted = obj["scope"] as? String,
           !granted.split(separator: " ").contains(Substring(planScope)) {
            return .failure(.planNotEnabled)
        }
        let refresh = (obj["refresh_token"] as? String) ?? previous?.refreshToken ?? ""
        guard !refresh.isEmpty else { return .failure(.noRefreshToken) }
        let lifetime = (obj["expires_in"] as? Double) ?? Double((obj["expires_in"] as? Int) ?? 3600)

        var email = previous?.email
        var name = previous?.name
        let idToken = (obj["id_token"] as? String) ?? previous?.idToken ?? ""
        if let fresh = obj["id_token"] as? String {
            // The token came straight from the token endpoint over TLS, so its claims are checked rather than its
            // signature (OpenID Connect Core 3.1.3.7).
            guard let claims = jwtClaims(fresh) else { return .failure(.badIDToken("unreadable")) }
            if let iss = claims["iss"] as? String, iss != issuer { return .failure(.badIDToken("issuer")) }
            let audiences = (claims["aud"] as? [String]) ?? [(claims["aud"] as? String) ?? ""]
            if !audiences.contains(clientID) { return .failure(.badIDToken("audience")) }
            if let nonce, (claims["nonce"] as? String) != nonce { return .failure(.badIDToken("nonce")) }
            email = (claims["email"] as? String) ?? email
            name = (claims["name"] as? String) ?? name
        } else if previous == nil {
            return .failure(.badIDToken("missing"))
        }
        return .success(Credential(clientID: clientID, accessToken: access, refreshToken: refresh, idToken: idToken,
                                   expiresAt: now.addingTimeInterval(lifetime), email: email, name: name))
    }

    /// The token endpoint's error codes in the app's terms.
    public static func tokenFailure(code: String) -> TokenFailure {
        switch code {
        case "invalid_grant", "refresh_token_expired", "refresh_token_reused", "refresh_token_invalidated":
            return .signInAgain
        default:
            return .other(code)
        }
    }

    /// The payload of a JWT without checking its signature.
    public static func jwtClaims(_ jwt: String) -> [String: Any]? {
        let parts = jwt.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var b64 = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b64.count % 4 != 0 { b64 += "=" }
        guard let data = Data(base64Encoded: b64) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    // MARK: - Plan errors

    /// The plan-usage refusals OpenAI names, in the order the docs list them.
    public enum PlanRefusal: String, Equatable, Sendable {
        /// 429: the plan's shared window or this app's weekly cap is used up.
        case usageLimit = "subscription_sharing_usage_limit_exceeded"
        /// 503: plan usage is briefly unavailable.
        case unavailable = "subscription_sharing_usage_unavailable"
        /// 403: not available for this user, workspace or policy.
        case notEligible = "subscription_sharing_user_not_eligible"
        /// 400: the request asked for something plan usage does not do.
        case unsupported = "subscription_sharing_unsupported_capability"
    }

    /// The refusal an error body names, read from `{"error":{"code":…}}`, a top-level `code`, or the `{"detail":…}`
    /// shape direct admission can answer with.
    public static func planRefusal(in data: Data) -> PlanRefusal? {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return planRefusal(inText: String(data: data, encoding: .utf8) ?? "")
        }
        if let err = obj["error"] as? [String: Any], let code = err["code"] as? String,
           let refusal = PlanRefusal(rawValue: code) { return refusal }
        if let code = obj["code"] as? String, let refusal = PlanRefusal(rawValue: code) { return refusal }
        if let detail = obj["detail"] as? String { return planRefusal(inText: detail) }
        if let detail = obj["detail"] as? [String: Any], let code = detail["code"] as? String {
            return PlanRefusal(rawValue: code)
        }
        return nil
    }

    static func planRefusal(inText text: String) -> PlanRefusal? {
        [PlanRefusal.usageLimit, .unavailable, .notEligible, .unsupported].first { text.contains($0.rawValue) }
    }

    // MARK: - Models

    /// The model slugs the plan offers, in the order OpenAI lists them. Rows not meant for a picker are left out.
    public static func modelSlugs(fromModelsResponse data: Data) -> [String] {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [] }
        let rows = (obj["models"] as? [[String: Any]]) ?? (obj["data"] as? [[String: Any]]) ?? []
        return rows.compactMap { row in
            if let visibility = row["visibility"] as? String, visibility != "list" { return nil }
            let slug = (row["slug"] as? String) ?? (row["id"] as? String) ?? ""
            return slug.isEmpty ? nil : slug
        }
    }

    /// What "Auto" uses: the newest `mini`, else the newest `nano`, else the newest general model. Food photos are simple.
    /// The list carries no price or vision info, so this goes by the slug.
    public static func cheapestChatModel(in slugs: [String]) -> String? {
        for tier in ["mini", "nano"] {
            let tiered = slugs.filter { s in
                let parts = s.lowercased().split(separator: "-")
                return parts.first == "gpt" && parts.contains(Substring(tier)) && Set(parts).isDisjoint(with: ["codex", "oss", "pro"])
            }
            if let best = tiered.max(by: { versionKey($0).lexicographicallyPrecedes(versionKey($1)) }) { return best }
        }
        return recommendedChatModel(in: slugs)
    }

    private static func versionKey(_ slug: String) -> [Int] {
        (slug.split(separator: "-").dropFirst().first ?? "").split(separator: ".").map { Int($0) ?? 0 }
    }

    /// The newest general GPT model the plan offers, e.g. `gpt-6.2-sol`. Coding models, the small tiers and the slow
    /// `pro` tier are passed over. Read from the list, because it changes with every OpenAI release.
    public static func recommendedChatModel(in slugs: [String]) -> String? {
        func version(_ slug: String) -> (Int, Int)? {
            let parts = slug.lowercased().split(separator: "-")
            guard parts.count >= 2, parts[0] == "gpt",
                  Set(parts).isDisjoint(with: ["codex", "oss", "mini", "nano", "pro"]) else { return nil }
            let numbers = parts[1].split(separator: ".").map { Int($0) }
            guard let major = numbers.first ?? nil else { return nil }
            return (major, numbers.count > 1 ? numbers[1] ?? 0 : 0)
        }
        var best: (slug: String, version: (Int, Int))?
        for slug in slugs {
            if let v = version(slug), best.map({ v > $0.version }) ?? true { best = (slug, v) }
        }
        return best?.slug ?? slugs.first
    }

    // MARK: - Helpers

    /// base64url of SHA-256 over the verifier, without padding.
    public static func codeChallenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    /// A random URL-safe token of `bytes` random bytes.
    public static func randomToken(bytes: Int) -> String {
        var generator = SystemRandomNumberGenerator()
        return base64URL(Data((0..<bytes).map { _ in UInt8.random(in: 0...255, using: &generator) }))
    }

    /// A new installation's `ext_agent_host_id`: an opaque UUID URN, never anything that identifies the person.
    public static func newHostID() -> String { "urn:uuid:" + UUID().uuidString.lowercased() }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// `application/x-www-form-urlencoded`, the same encoding for the query and the token bodies.
    public static func formEncode(_ items: [(String, String)]) -> String {
        // ASCII only: `CharacterSet.alphanumerics` would let non-ASCII letters through unencoded.
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        func enc(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s }
        return items.map { enc($0.0) + "=" + enc($0.1) }.joined(separator: "&")
    }
}
