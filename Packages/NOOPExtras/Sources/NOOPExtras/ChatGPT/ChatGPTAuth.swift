import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The stored ChatGPT sign-in: one attempt at a time, the tokens in the Keychain, and a fresh access token on demand.
///
/// Refresh tokens change on every refresh and a reused one is refused, so this actor runs one refresh at a time.
public actor ChatGPTAuth {
    static let key = ProviderFactory.keyName(.chatgpt)
    static let hostKey = "chatgpt.hostID"
    static let clientKey = "chatgpt.clientID"

    nonisolated let secrets: SecretStore
    let transport: HTTPTransport
    private var pending: ChatGPTSignIn.Attempt?
    private var refreshing: Task<ChatGPTSignIn.Credential, Error>?
    private var model: String?

    public init(secrets: SecretStore, transport: HTTPTransport) {
        self.secrets = secrets; self.transport = transport
    }

    nonisolated var stored: ChatGPTSignIn.Credential? {
        secrets.get(Self.key).flatMap(ChatGPTSignIn.Credential.from(json:))
    }

    /// Shown under "Signed in as"; nil when signed out.
    public nonisolated var account: String? { stored?.accountLabel }

    // MARK: sign-in

    public enum Outcome: Equatable, Sendable { case signedIn(String), cancelled, failed(String) }

    /// The address for the system browser. The app id OpenAI issued and this phone's id are reused every time.
    public func begin(port: Int) -> URL {
        let host = secrets.get(Self.hostKey) ?? ChatGPTSignIn.newHostID()
        secrets.set(Self.hostKey, host)
        let attempt = ChatGPTSignIn.newAttempt(port: port, issuedClientID: secrets.get(Self.clientKey))
        pending = attempt
        return ChatGPTSignIn.authorizeURL(for: attempt, hostID: host)
    }

    public func cancel() { pending = nil }

    /// Checks the browser's callback, swaps its code for tokens and stores them. An attempt works once.
    public func finish(requestTarget: String) async -> Outcome {
        guard let attempt = pending, let query = ChatGPTSignIn.callbackQuery(fromRequestTarget: requestTarget) else {
            return .failed("This sign-in was already used. Start again.")
        }
        pending = nil
        switch ChatGPTSignIn.callbackOutcome(query: query, attempt: attempt) {
        case .denied: return .cancelled
        case .failed(.provider(let why)): return .failed(why)
        case .failed: return .failed("The answer from ChatGPT didn't match this sign-in. Try again.")
        case .code(let code, let clientID):
            do {
                let c = try await token(ChatGPTSignIn.codeExchangeBody(code: code, attempt: attempt, clientID: clientID),
                                        clientID: clientID, nonce: attempt.nonce, previous: nil)
                secrets.set(Self.clientKey, clientID)
                secrets.set(Self.key, c.json)
                model = nil
                return account == nil ? .failed("The sign-in couldn't be saved on this phone.") : .signedIn(c.accountLabel)
            } catch {
                return .failed((error as? ProviderError)?.message ?? "The sign-in failed. Try again.")
            }
        }
    }

    /// Forgets the tokens here even when OpenAI can't be reached to end them there.
    public func signOut() async {
        let old = stored
        secrets.set(Self.key, nil)
        model = nil
        if let old { _ = try? await transport.send(form(ChatGPTSignIn.revokeEndpoint, ChatGPTSignIn.revokeBody(old))) }
    }

    // MARK: use

    func accessToken() async throws -> String {
        guard let c = stored else { throw ProviderError.signInAgain }
        guard c.needsRefresh(now: Date()) else { return c.accessToken }
        if let refreshing { return try await refreshing.value.accessToken }
        let task = Task { try await token(ChatGPTSignIn.refreshBody(c), clientID: c.clientID, nonce: nil, previous: c) }
        refreshing = task
        defer { refreshing = nil }
        do {
            let fresh = try await task.value
            // Signed out or in again meanwhile: leave what is stored now alone.
            if stored?.refreshToken == c.refreshToken { secrets.set(Self.key, fresh.json) }
            return fresh.accessToken
        } catch ProviderError.signInAgain {
            if stored?.refreshToken == c.refreshToken { secrets.set(Self.key, nil) }
            throw ProviderError.signInAgain
        }
    }

    /// The models the plan lists, for the picker in Settings.
    public func availableModels() async throws -> [String] {
        let req = try URLRequest.json(ChatGPTSignIn.modelsEndpoint, method: "GET",
                                      headers: ["Authorization": "Bearer \(try await accessToken())"])
        return ChatGPTSignIn.modelSlugs(fromModelsResponse: try await sendPlanRequest(req, transport: transport))
    }

    /// What "Auto" uses (cheap and fast), looked up once per app start.
    func recommendedModel() async throws -> String {
        if let model { return model }
        guard let best = ChatGPTSignIn.cheapestChatModel(in: try await availableModels()) else { throw ProviderError.planNotAllowed }
        model = best
        return best
    }

    private func form(_ url: URL, _ body: Data) -> URLRequest {
        var r = URLRequest(url: url, timeoutInterval: 30)
        r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        r.httpBody = body
        return r
    }

    private func token(_ body: Data, clientID: String, nonce: String?,
                       previous: ChatGPTSignIn.Credential?) async throws -> ChatGPTSignIn.Credential {
        let data: Data, resp: HTTPURLResponse
        do { (data, resp) = try await transport.send(form(ChatGPTSignIn.tokenEndpoint, body)) }
        catch { throw ProviderError.from(transport: error) }
        if resp.statusCode >= 500 { throw ProviderError.server(resp.statusCode) }
        if resp.statusCode == 429 { throw ProviderError.rateLimited }
        switch ChatGPTSignIn.credential(fromTokenResponse: data, clientID: clientID, nonce: nonce, previous: previous, now: Date()) {
        case .success(let c): return c
        case .failure(.signInAgain): throw ProviderError.signInAgain
        case .failure(.planNotEnabled): throw ProviderError.planNotAllowed
        case .failure(.other(let code)): throw ProviderError.badRequest(code)
        case .failure: throw ProviderError.badRequest("The sign-in couldn't be confirmed.")
        }
    }
}

/// Plan refusals arrive with several statuses, so their code is read before the status is.
func sendPlanRequest(_ req: URLRequest, transport: HTTPTransport) async throws -> Data {
    let data: Data, resp: HTTPURLResponse
    do { (data, resp) = try await transport.send(req) } catch { throw ProviderError.from(transport: error) }
    let status = resp.statusCode
    if (200..<300).contains(status) { return data }
    if let refusal = ChatGPTSignIn.planRefusal(in: data) {
        if case .unsupported = refusal { throw ProviderError.badRequest(planText(status: status, data)) }
        throw ProviderError.from(refusal)
    }
    if status == 401 { throw ProviderError.signInAgain }
    switch ProviderError.from(status: status, body: data) ?? .server(status) {
    case .auth, .badRequest: throw ProviderError.badRequest(planText(status: status, data))   // the body says why
    case let other: throw other
    }
}

/// "HTTP 400: code (param): message", from whatever shape the refusal came in.
func planText(status: Int, _ data: Data) -> String {
    var code: String?, param: String?, text: String?
    if let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
        let err = (obj["error"] as? [String: Any]) ?? (obj["detail"] as? [String: Any]) ?? obj
        code = err["code"] as? String; param = err["param"] as? String
        text = (err["message"] as? String) ?? (obj["error"] as? String) ?? (obj["detail"] as? String)
    } else {
        text = String(decoding: data.prefix(200), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    let codePart = code.map { c in param.map { p in "\(c) (\(p))" } ?? c }
    let what = [codePart, text].compactMap { $0 }.filter { !$0.isEmpty }
    return "HTTP \(status)" + (what.isEmpty ? "" : ": " + what.joined(separator: ": "))
}

extension ProviderError {
    static func from(_ refusal: ChatGPTSignIn.PlanRefusal) -> ProviderError {
        switch refusal {
        case .usageLimit: return .planLimit
        case .unavailable: return .server(503)
        case .notEligible: return .planNotAllowed
        case .unsupported: return .badRequest("ChatGPT plans don't support this request.")
        }
    }
}
