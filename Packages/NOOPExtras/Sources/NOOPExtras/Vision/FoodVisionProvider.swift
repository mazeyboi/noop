import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// One meal photo to estimate.
public struct EstimateRequest: Sendable {
    public var image: Data          // JPEG, already downscaled
    public var hint: String?
    public var meal: MealType
    public var at: Date
    public var timeZone: TimeZone

    public init(image: Data, hint: String?, meal: MealType, at: Date, timeZone: TimeZone = .current) {
        self.image = image; self.hint = hint; self.meal = meal; self.at = at; self.timeZone = timeZone
    }
}

/// An AI service that turns a meal photo into a `FoodEstimate`. Adapters only translate formats;
/// prompt, schema and identification parsing are shared.
public protocol FoodVisionProvider: Sendable {
    var kind: ProviderKind { get }
    var model: String { get }
    func estimate(_ request: EstimateRequest) async throws -> FoodEstimate
    /// One question, one JSON answer in the given shape. `image` is a JPEG.
    func reply(system: String, text: String, image: Data?, schema: ReplySchema) async throws -> String
}

extension FoodVisionProvider {
    public func estimate(_ r: EstimateRequest) async throws -> FoodEstimate {
        try FoodEstimate.parseIdentification(try await reply(system: EstimatePrompt.system, text: EstimatePrompt.userText(r),
                                                             image: r.image, schema: .estimate))
    }
}

public enum ProviderKind: String, CaseIterable, Codable, Sendable, Identifiable {
    case chatgpt
    public var id: String { rawValue }
}

public enum ProviderError: Error, Equatable, Sendable {
    case notConfigured
    case offline
    case timeout
    case rateLimited
    case server(Int)
    case auth(Int)
    case badRequest(String)
    case refused(String)
    case malformed(String)
    case signInAgain
    case planLimit
    case planNotAllowed
    /// HTTP 413: the photo itself is too big for the provider.
    case tooLarge
    /// Anything between the phone and ChatGPT that is not plainly "no internet" (TLS, bad response...). The text is raw.
    case network(String)

    /// Retryable errors keep the photo pending and are tried again later on their own.
    public var isRetryable: Bool {
        switch self {
        case .offline, .timeout, .rateLimited, .server, .malformed, .planLimit, .network: return true
        case .notConfigured, .auth, .badRequest, .refused, .signInAgain, .planNotAllowed, .tooLarge: return false
        }
    }

    /// Plain words for the person. Says "internet" only when the internet really is the problem.
    public var message: String {
        switch self {
        case .notConfigured: return "Set up an AI provider in Food settings"
        case .offline: return "No internet. It will be read when you're back online."
        case .timeout: return "ChatGPT took too long. It will retry."
        case .rateLimited: return "ChatGPT is rate limiting this phone. It will retry."
        case .server(let c): return "ChatGPT had a problem (\(c)). It will retry."
        case .auth(let c): return "ChatGPT refused the photo (HTTP \(c)). Sign in again, or try again later."
        case .badRequest(let m): return "ChatGPT refused the photo: \(m)"
        case .refused(let m): return "Couldn't estimate: \(m) Tap to retry or enter it manually."
        case .malformed: return "ChatGPT's answer couldn't be read. It will retry."
        case .signInAgain: return "Sign in again: your ChatGPT sign-in has ended."
        case .planLimit: return "Your ChatGPT plan's limit is used up. It will retry later."
        case .planNotAllowed: return "This ChatGPT account can't be used in other apps. Check its settings."
        case .tooLarge: return "The photo is too large for ChatGPT. Choose a smaller photo or enter the meal manually."
        case .network: return "Couldn't reach ChatGPT. It will retry."
        }
    }

    /// The raw reason (status, code, system error) for the small "Details" line. Nil when `message` says it all.
    public var detail: String? {
        switch self {
        case .server(let c), .auth(let c): return "HTTP \(c)"
        case .badRequest(let m), .malformed(let m), .network(let m): return m
        case .tooLarge: return "HTTP 413"
        case .rateLimited: return "HTTP 429"
        case .planLimit: return "subscription_sharing_usage_limit_exceeded"
        case .planNotAllowed: return "subscription_sharing_user_not_eligible"
        default: return nil
        }
    }

    /// What is saved on the entry: the message, then the details on a second line (see `FoodEntry.errorDetail`).
    public var stored: String { detail.map { message + "\n" + $0 } ?? message }

    /// Any error from the network layer, in the app's terms. Never "offline" unless it is.
    static func from(transport e: Error) -> ProviderError {
        if let p = e as? ProviderError { return p }
        if e is CancellationError { return .network("cancelled") }
        return from(urlError: e) ?? .network(String(describing: e))
    }

    static func from(urlError e: Error) -> ProviderError? {
        guard let u = e as? URLError else { return nil }
        switch u.code {
        case .timedOut: return .timeout
        case .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .networkConnectionLost,
             .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff:
            return .offline
        default: return .network("URLError \(u.code.rawValue)")
        }
    }

    static func from(status: Int, body: Data) -> ProviderError? {
        switch status {
        case 200..<300: return nil
        case 401, 403: return .auth(status)
        case 408: return .timeout
        case 413: return .tooLarge
        case 429: return .rateLimited
        case 500...: return .server(status)
        default: return .badRequest(errorMessage(body) ?? "HTTP \(status)")
        }
    }

    /// `{"error":{"message":…}}` or `{"error":"…"}`.
    static func errorMessage(_ body: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return nil }
        if let e = obj["error"] as? [String: Any], let m = e["message"] as? String { return m }
        if let m = obj["error"] as? String { return m }
        if let m = obj["detail"] as? String { return String(m.prefix(200)) }
        return nil
    }
}

/// The provider Oliver picked (stored in the extras kv table; the key lives in the Keychain).
public struct ProviderSettings: Codable, Equatable, Sendable {
    public var kind: ProviderKind
    public var model: String
    public var baseURL: String?

    public init(kind: ProviderKind, model: String, baseURL: String?) {
        self.kind = kind; self.model = model; self.baseURL = baseURL
    }

    public static let kvKey = "provider.settings"
    public static let chatGPT = ProviderSettings(kind: .chatgpt, model: ChatGPTProvider.autoModel, baseURL: nil)

    /// nil when nothing is configured: there is deliberately no default provider.
    public static func load(from json: String?) -> ProviderSettings? {
        guard let json, let s = try? JSONDecoder().decode(ProviderSettings.self, from: Data(json.utf8)) else { return nil }
        return s
    }

    public var json: String { String(decoding: (try? JSONEncoder().encode(self)) ?? Data(), as: UTF8.self) }
}

public enum ProviderFactory {
    public static func keyName(_ kind: ProviderKind) -> String { "provider.\(kind.rawValue).key" }

    public static func make(settings: ProviderSettings?, secrets: SecretStore,
                            transport: HTTPTransport, chatGPT: ChatGPTAuth? = nil) -> FoodVisionProvider? {
        guard let s = settings else { return nil }
        let model = s.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else { return nil }
        switch s.kind {
        case .chatgpt:
            guard let chatGPT, chatGPT.account != nil else { return nil }
            return ChatGPTProvider(auth: chatGPT, model: model, transport: transport)
        }
    }
}
