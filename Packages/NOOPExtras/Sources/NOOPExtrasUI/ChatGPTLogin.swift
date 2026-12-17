#if os(iOS)
import AuthenticationServices
import Foundation
import Network
import NOOPExtras
import UIKit

/// Copied from NOOP Forge (DX23876/noop_forge, Strand/AI, PolyForm Noncommercial 1.0.0).
/// Sign in with ChatGPT on Apple: a loopback listener on `127.0.0.1` for the length of one attempt, and the system
/// browser sheet (`ASWebAuthenticationSession`), which OpenAI requires instead of a web view.
///
/// The browser lands on `http://127.0.0.1:<port>/auth/callback`. The listener hands that request to
/// `ChatGPTAuth.finish`, which checks it, exchanges the code and stores the sign-in, then answers with a small
/// page that redirects to `noop://chatgpt-signed-in`. That URL is the sheet's callback, so the sheet closes by itself.
@MainActor
final class ChatGPTLogin: NSObject, ASWebAuthenticationPresentationContextProviding {
    /// The port OpenAI's examples use, tried first; any free port works after that, since only the port may vary.
    static let preferredPort: UInt16 = 1455

    private var listener: NWListener?
    private var webSession: ASWebAuthenticationSession?
    private var continuation: CheckedContinuation<ChatGPTAuth.Outcome, Never>?
    /// True once the callback arrived and its code is being exchanged. Closing the sheet then no longer cancels:
    /// the exchange is already under way and its outcome is the one to report.
    private var exchanging = false
    private let auth: ChatGPTAuth

    init(auth: ChatGPTAuth) {
        self.auth = auth
    }

    /// Runs one sign-in to its end: signed in, cancelled, or failed with a reason to show.
    func signIn() async -> ChatGPTAuth.Outcome {
        let port: UInt16
        do {
            port = try await startListener()
        } catch {
            return .failed("Couldn't start the sign-in. Try again.")
        }
        let url = await auth.begin(port: Int(port))
        let outcome = await withCheckedContinuation { (cont: CheckedContinuation<ChatGPTAuth.Outcome, Never>) in
            continuation = cont
            let web = ASWebAuthenticationSession(url: url, callbackURLScheme: Self.callbackScheme) {
                [weak self] _, error in
                // The sheet closes either through the redirect the callback page sends (the listener has already
                // resolved the attempt) or because the person closed it.
                Task { @MainActor in
                    guard let self else { return }
                    if error != nil, !self.exchanging {
                        await self.auth.cancel()
                        self.resolve(.cancelled)
                    }
                }
            }
            web.presentationContextProvider = self
            // Keep the browser's ChatGPT session: someone already signed in to ChatGPT in Safari is not asked again.
            web.prefersEphemeralWebBrowserSession = false
            webSession = web
            if !web.start() {
                resolve(.failed("Couldn't open the sign-in page."))
            }
        }
        stop()
        return outcome
    }

    private func resolve(_ outcome: ChatGPTAuth.Outcome) {
        guard let continuation else { return }
        self.continuation = nil
        continuation.resume(returning: outcome)
    }

    private func stop() {
        listener?.cancel()
        listener = nil
        webSession?.cancel()   // closes the sheet if the page's redirect has not done it yet
        webSession = nil
    }

    // MARK: Listener

    private func startListener() async throws -> UInt16 {
        do {
            return try await listen(on: NWEndpoint.Port(rawValue: Self.preferredPort)!)
        } catch {
            return try await listen(on: .any)
        }
    }

    /// Listens on `127.0.0.1` only, never on the network, and answers with the port it got.
    private func listen(on port: NWEndpoint.Port) async throws -> UInt16 {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: port)
        parameters.allowLocalEndpointReuse = true
        let listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            Task { @MainActor in self?.serve(connection) }
        }
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<UInt16, Error>) in
            var resumed = false
            listener.stateUpdateHandler = { state in
                Task { @MainActor in
                    guard !resumed else { return }
                    switch state {
                    case .ready:
                        resumed = true
                        cont.resume(returning: listener.port?.rawValue ?? port.rawValue)
                    case .failed(let error):
                        resumed = true
                        listener.cancel()
                        cont.resume(throwing: error)
                    default:
                        break
                    }
                }
            }
            self.listener = listener
            listener.start(queue: .main)
        }
    }

    /// The most a request line may take; the callback's is well under this.
    static let maxRequestBytes = 16_384

    /// Reads one request, answers it, closes. Only the callback path is acted on; anything else (a favicon) gets 404.
    private func serve(_ connection: NWConnection) {
        connection.start(queue: .main)
        readRequestLine(connection, buffered: Data())
    }

    /// Reads until the request line is complete: it can arrive split over several reads.
    private func readRequestLine(_ connection: NWConnection, buffered: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: Self.maxRequestBytes) {
            [weak self] data, _, isComplete, error in
            Task { @MainActor in
                guard let self else { connection.cancel(); return }
                let request = buffered + (data ?? Data())
                if !Self.hasRequestLine(request), !isComplete, error == nil, request.count < Self.maxRequestBytes {
                    self.readRequestLine(connection, buffered: request)
                    return
                }
                await self.answer(connection, request: String(decoding: request, as: UTF8.self))
            }
        }
    }

    private func answer(_ connection: NWConnection, request: String) async {
        guard let target = Self.requestTarget(request), ChatGPTSignIn.callbackQuery(fromRequestTarget: target) != nil else {
            Self.respond(connection, status: "404 Not Found", body: "")
            return
        }
        exchanging = true
        let outcome = await auth.finish(requestTarget: target)
        Self.respond(connection, status: "200 OK", body: Self.callbackPage(outcome))
        resolve(outcome)
    }

    /// Whether `data` holds a whole request line, ended by a line break.
    nonisolated static func hasRequestLine(_ data: Data) -> Bool { data.contains(0x0A) }

    /// The target of a complete HTTP request line, `GET /auth/callback?… HTTP/1.1`. Nil for a line without its
    /// line break, so a truncated read is never taken for a whole target.
    nonisolated static func requestTarget(_ request: String) -> String? {
        guard let end = request.firstIndex(where: { $0 == "\n" || $0 == "\r\n" }) else { return nil }
        let line = request[..<end].trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = line.split(separator: " ")
        guard parts.count >= 2, parts[0] == "GET" else { return nil }
        return String(parts[1])
    }

    private static func respond(_ connection: NWConnection, status: String, body: String) {
        let bytes = Data(body.utf8)
        let head = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(bytes.count)\r\n"
            + "Cache-Control: no-store\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + bytes, completion: .contentProcessed { _ in connection.cancel() })
    }

    /// The app's own URL scheme (`project.yml`).
    static let callbackScheme = "noop"

    /// The small page the browser shows once the callback has been read. Its redirect closes the sheet.
    private static func callbackPage(_ outcome: ChatGPTAuth.Outcome) -> String {
        let line: String
        switch outcome {
        case .signedIn: line = "You're signed in. You can go back to NOOP."
        case .cancelled: line = "Sign-in was cancelled. You can go back to NOOP."
        case .failed(let why): line = why
        }
        let escaped = line.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
        return """
        <!DOCTYPE html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width">
        <meta http-equiv="refresh" content="0;url=\(callbackScheme)://chatgpt-signed-in"><title>NOOP</title></head>
        <body style="font-family:-apple-system,system-ui,sans-serif;padding:2em">\(escaped)</body></html>
        """
    }

    // MARK: ASWebAuthenticationPresentationContextProviding

    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
            return scene?.keyWindow ?? scene?.windows.first ?? ASPresentationAnchor()
        }
    }
}
#endif
