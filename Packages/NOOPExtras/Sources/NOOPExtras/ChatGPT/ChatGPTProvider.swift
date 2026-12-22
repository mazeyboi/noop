import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Meal photos on the person's own ChatGPT plan, through OpenAI's public Responses API.
/// Plan use requires `store: false` and `stream: true`, and refuses limits such as `max_output_tokens`.
public struct ChatGPTProvider: FoodVisionProvider {
    /// Picks the cheapest capable model the plan offers (see `cheapestChatModel`).
    public static let autoModel = "auto"

    public let kind = ProviderKind.chatgpt
    public let model: String
    let auth: ChatGPTAuth
    let transport: HTTPTransport

    public init(auth: ChatGPTAuth, model: String, transport: HTTPTransport) {
        self.auth = auth; self.model = model; self.transport = transport
    }

    public func reply(system: String, text: String, image: Data?, schema: ReplySchema) async throws -> String {
        let slug = model == Self.autoModel ? try await auth.recommendedModel() : model
        var content: [[String: Any]] = [["type": "input_text", "text": text]]
        if let image {
            content.append(["type": "input_image", "image_url": "data:image/jpeg;base64,\(image.base64EncodedString())"])
        }
        let body: [String: Any] = [
            "model": slug,
            "instructions": system,
            "input": [["role": "user", "content": content] as [String: Any]],
            "text": ["format": ["type": "json_schema", "name": schema.name, "strict": true, "schema": schema.json] as [String: Any]],
            "store": false,
            "stream": true,
        ]
        let req = try URLRequest.json(ChatGPTSignIn.responsesEndpoint, body: body, timeout: 60, headers: [
            "Authorization": "Bearer \(try await auth.accessToken())", "Accept": "text/event-stream",
        ])
        return try Self.answer(fromStream: try await sendPlanRequest(req, transport: transport))
    }

    /// The whole answer from the recorded event stream. It counts only once `response.completed` arrived.
    static func answer(fromStream data: Data) throws -> String {
        var text = "", refusal = ""
        for line in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline) where line.hasPrefix("data:") {
            guard let e = try? JSONSerialization.jsonObject(with: Data(line.dropFirst(5).utf8)) as? [String: Any],
                  let type = e["type"] as? String else { continue }
            switch type {
            case "response.output_text.delta": text += e["delta"] as? String ?? ""
            case "response.refusal.delta": refusal += e["delta"] as? String ?? ""
            case "response.completed":
                if !refusal.isEmpty { throw ProviderError.refused(refusal) }
                return text
            case "response.failed", "error":
                let error = ((e["response"] as? [String: Any])?["error"] ?? e["error"]) as? [String: Any] ?? e
                if let code = error["code"] as? String, let plan = ChatGPTSignIn.PlanRefusal(rawValue: code) {
                    throw ProviderError.from(plan)
                }
                throw streamFailure(error)
            case "response.incomplete":
                let why = ((e["response"] as? [String: Any])?["incomplete_details"] as? [String: Any])?["reason"] as? String
                if why == "content_filter" { throw ProviderError.refused("ChatGPT's content filter blocked this photo.") }
                throw ProviderError.malformed("incomplete: \(why ?? "no reason")")
            default: break
            }
        }
        throw ProviderError.malformed("the reply was cut off")
    }
}

/// A failure that arrived inside the stream: transient codes retry, anything else shows ChatGPT's own words.
private func streamFailure(_ error: [String: Any]) -> ProviderError {
    let code = error["code"] as? String ?? "", message = error["message"] as? String ?? ""
    if code == "rate_limit_exceeded" { return .rateLimited }
    if ["server_error", "overloaded", "service_unavailable", "timeout"].contains(where: { code.contains($0) }) { return .server(500) }
    let param = (error["param"] as? String).map { " (\($0))" } ?? ""
    let what = [code.isEmpty ? nil : code + param, message.isEmpty ? nil : message].compactMap { $0 }
    return .badRequest("The answer failed" + (what.isEmpty ? "" : ": " + what.joined(separator: ": ")))
}
