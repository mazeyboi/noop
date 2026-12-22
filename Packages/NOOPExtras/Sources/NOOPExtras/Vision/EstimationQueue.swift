import Foundation

/// Meal photos saved on the phone (downscaled JPEGs), uploaded to the server on sync.
public final class PhotoStore: @unchecked Sendable {
    public let directory: URL
    let store: ExtrasStore

    public init(directory: URL, store: ExtrasStore) throws {
        self.directory = directory
        self.store = store
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    public static func defaultDirectory() throws -> URL {
        try ExtrasDatabase.defaultURL().deletingLastPathComponent().appendingPathComponent("Photos", isDirectory: true)
    }

    /// Saves a JPEG and returns its id (also the server's photo id).
    public func save(jpeg: Data) throws -> String {
        let id = UUID().uuidString.lowercased()
        try jpeg.write(to: url(id: id), options: .atomic)
        try store.addPhoto(id: id, fileName: "\(id).jpg")
        return id
    }

    public func url(id: String) -> URL { directory.appendingPathComponent("\(id).jpg") }

    /// Stores a photo fetched back from the server under its existing id.
    public func write(id: String, jpeg: Data) throws {
        // the id becomes a file name: letters, digits, - and _ only (as the server enforces)
        guard !id.isEmpty, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return }
        try jpeg.write(to: url(id: id), options: .atomic)
    }

    public func data(id: String) -> Data? { try? Data(contentsOf: url(id: id)) }
}

extension ExtrasStore {
    func addPhoto(id: String, fileName: String) throws {
        try db.write { db in
            try db.execute(sql: "INSERT OR IGNORE INTO photo (id, fileName, uploaded, createdAt) VALUES (?, ?, 0, ?)",
                           arguments: [id, fileName, Date().timeIntervalSince1970])
        }
    }

    public func photosToUpload() throws -> [String] {
        try db.read { try String.fetchAll($0, sql: "SELECT id FROM photo WHERE NOT uploaded ORDER BY createdAt") }
    }

    public func markPhotoUploaded(id: String) throws {
        try db.write { try $0.execute(sql: "UPDATE photo SET uploaded = 1 WHERE id = ?", arguments: [id]) }
    }
}

/// Prepare photo estimates for review when a provider is configured and the phone is online.
public final class EstimationQueue: @unchecked Sendable {
    /// After this many retryable failures an entry waits for a tap on "retry".
    public static let maxAttempts = 8

    let store: ExtrasStore
    let photos: PhotoStore
    let provider: () -> FoodVisionProvider?
    let timeZone: TimeZone
    private let lock = NSLock()
    private var running = false
    private var inFlight = Set<String>()

    public init(store: ExtrasStore, photos: PhotoStore, provider: @escaping () -> FoodVisionProvider?,
                timeZone: TimeZone = .current) {
        self.store = store; self.photos = photos; self.provider = provider; self.timeZone = timeZone
    }

    private enum Outcome { case estimated, stop, other }

    private func claim(_ id: String) -> Bool { lock.withLock { inFlight.insert(id).inserted } }
    private func release(_ id: String) { _ = lock.withLock { inFlight.remove(id) } }

    /// Estimates every pending entry it can, including ones added while it runs. Returns how many were
    /// estimated. Never throws: failures are recorded on the entries themselves.
    @discardableResult
    public func runPending() async -> Int {
        guard lock.withLock({ () -> Bool in if running { return false }; running = true; return true }) else { return 0 }
        defer { lock.withLock { running = false } }

        guard let provider = provider() else {
            let pending = (try? store.pendingEntries().filter { $0.attempts < Self.maxAttempts }) ?? []
            for e in pending where e.error != ProviderError.notConfigured.message {
                updateWaiting(e.id) { $0.error = ProviderError.notConfigured.message }
            }
            return 0
        }
        var done = 0
        var seen = Set<String>()
        while true {
            let batch = (try? store.pendingEntries().filter { $0.attempts < Self.maxAttempts && !seen.contains($0.id) }) ?? []
            if batch.isEmpty { break }
            for e in batch {
                seen.insert(e.id)
                guard claim(e.id) else { continue }       // being estimated by estimate(entryId:)
                let outcome = await process(e, provider)
                release(e.id)
                switch outcome {
                case .estimated: done += 1
                case .stop: return done
                case .other: break
                }
            }
        }
        return done
    }

    /// Estimates one entry now (a photo just taken), whether or not a backlog pass is running.
    @discardableResult
    public func estimate(entryId: String) async -> Bool {
        guard let e = try? store.entry(id: entryId), e.needsEstimate else { return false }
        guard let provider = provider() else {
            updateWaiting(e.id) { $0.error = ProviderError.notConfigured.message }
            return false
        }
        guard claim(entryId) else { return false }
        defer { release(entryId) }
        return await process(e, provider) == .estimated
    }

    /// A second try at a draft, with a hint such as "made with cream". The draft changes only when it works.
    /// Returns what went wrong, or nil.
    public func estimateAgain(entryId: String, hint: String) async -> ProviderError? {
        guard let provider = provider() else { return .notConfigured }
        guard let e = try? store.entry(id: entryId), e.needsReview,
              let image = e.photoId.flatMap(photos.data(id:)), claim(entryId) else {
            return .badRequest("This entry changed. Close it and open it again.")
        }
        defer { release(entryId) }
        do {
            let est = try await provider.estimate(EstimateRequest(image: image, hint: hint, meal: e.meal, at: e.at,
                                                                  timeZone: timeZone))
            let items = await FoodMatcher.match(est, store: store, provider: provider)
            let saved = try? store.updateEntry(id: entryId) { f in
                guard f == e else { return false }
                f.aiOriginal = est
                f.aiProvider = provider.kind.rawValue
                f.aiModel = provider.model
                f.items = items
                f.hint = hint
                f.confidence = est.confidence
                f.note = est.note.isEmpty ? nil : est.note
                return true
            }
            return saved == nil ? .badRequest("This entry changed. Close it and open it again.") : nil
        } catch {
            return ProviderError.from(transport: error)
        }
    }

    private func updateWaiting(_ id: String, change: (inout FoodEntry) -> Void) {
        _ = try? store.updateEntry(id: id) { e in
            guard e.needsEstimate else { return false }
            change(&e)
            return true
        }
    }

    private func process(_ queued: FoodEntry, _ provider: FoodVisionProvider) async -> Outcome {
        // A queued row may have been discarded or confirmed while an earlier request ran.
        guard let e = try? store.entry(id: queued.id), e.needsEstimate else { return .other }
        guard let image = e.photoId.flatMap(photos.data(id:)) else {
            updateWaiting(e.id) {
                $0.status = .failed
                $0.error = "The photo is missing. Enter this meal manually."
            }
            return .other
        }
        let req = EstimateRequest(image: image, hint: e.hint, meal: e.meal, at: e.at, timeZone: timeZone)
        do {
            let est: FoodEstimate
            do {
                est = try await provider.estimate(req)
            } catch ProviderError.malformed {
                guard (try? store.entry(id: e.id))?.needsEstimate == true else { return .other }
                est = try await provider.estimate(req) // one immediate retry
            }
            let items = await FoodMatcher.match(est, store: store, provider: provider)
            guard !items.isEmpty, items.count == est.items.count,
                  items.allSatisfy({ $0.checkedTableDraftItem().isValidDraftPortion }) else {
                record(e.id, .malformed("an item had no usable name or weight"))
                return .other
            }
            return (try? store.applyEstimate(est, items: items, to: e.id, provider: provider.kind.rawValue, model: provider.model)) != nil
                ? .estimated : .other
        } catch let err as ProviderError {
            let wait = err == .offline || err == .timeout || err == .signInAgain
            updateWaiting(e.id) { f in
                f.error = err.stored
                if err.isRetryable || wait {
                    // No signal or an ended sign-in is not the photo's fault.
                    if !wait { f.attempts += 1 }
                    if f.attempts >= Self.maxAttempts {
                        f.error = err.message + " Automatic retries paused: tap to retry or enter the meal manually." + (err.detail.map { "\n" + $0 } ?? "")
                    }
                } else {
                    f.status = .failed
                }
            }
            return wait ? .stop : .other
        } catch {
            record(e.id, ProviderError.from(transport: error))   // never silent: the reason stays on the entry
            return .other
        }
    }

    private func record(_ id: String, _ err: ProviderError) {
        updateWaiting(id) { $0.error = err.stored; $0.attempts += 1 }
    }

    /// "Tap to retry": back to pending with a fresh attempt budget.
    public func retry(entryId: String) throws {
        try store.updateEntry(id: entryId) { e in
            guard e.status == .failed || e.needsEstimate else { return false }
            e.status = .pending
            e.attempts = 0
            e.error = nil
            return true
        }
    }
}
