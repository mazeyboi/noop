import Foundation

public enum SomaConnection {
    public enum Result: Equatable, Sendable {
        case connected, existing, denied, offline, failed, cancelled
    }

    /// Never send entries to test a link. A working credential wins over any incoming link.
    @MainActor
    public static func connect(_ candidate: String, base: URL, secrets: SecretStore,
                               transport: HTTPTransport) async -> Result {
        let saved = secrets.get(SyncConfig.tokenKey)
        func verify(_ value: String) async throws {
            try Task.checkCancellation()
            let api = SyncAPI(config: SyncConfig(baseURL: base, token: value), transport: transport)
            let name = try await api.whoami()
            try Task.checkCancellation()
            guard !name.isEmpty else { throw SyncError.invalidResponse }
        }
        do {
            if let saved {
                do {
                    try await verify(saved)
                    return .existing
                } catch SyncError.unauthorized where saved != candidate {
                    // Replacement is allowed only after an explicit rejection.
                }
            }
            try await verify(candidate)
            guard secrets.get(SyncConfig.tokenKey) == saved else { return .cancelled }
            try Task.checkCancellation()
            secrets.set(SyncConfig.tokenKey, candidate)
            return secrets.get(SyncConfig.tokenKey) == candidate ? .connected : .failed
        } catch {
            if Task.isCancelled { return .cancelled }
            switch error {
            case SyncError.unauthorized: return .denied
            case SyncError.unreachable: return .offline
            default: return .failed
            }
        }
    }
}
