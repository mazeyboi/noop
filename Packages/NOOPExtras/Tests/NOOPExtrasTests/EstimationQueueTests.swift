import XCTest
@testable import NOOPExtras

final class StubProvider: FoodVisionProvider, @unchecked Sendable {
    let kind: ProviderKind = .chatgpt
    let model = "stub-model"
    var results: [Result<FoodEstimate, ProviderError>]
    private(set) var calls = 0
    var onCall: ((Int) -> Void)?
    var replies: [Result<String, ProviderError>]
    private(set) var replyCalls = 0
    init(_ results: [Result<FoodEstimate, ProviderError>], replies: [Result<String, ProviderError>] = []) {
        self.results = results; self.replies = replies
    }
    func reply(system: String, text: String, image: Data?, schema: ReplySchema) async throws -> String {
        replyCalls += 1
        return try (replies.isEmpty ? .failure(.server(500)) : replies.removeFirst()).get()
    }
    func estimate(_ r: EstimateRequest) async throws -> FoodEstimate {
        calls += 1
        onCall?(calls)
        let r = results.isEmpty ? .failure(.server(500)) : results.removeFirst()
        return try r.get()
    }
}

final class EstimationQueueTests: XCTestCase {
    var store: ExtrasStore!
    var photos: PhotoStore!
    var tmp: URL!
    let est = FoodEstimate(items: [.init(name: "Pasta", grams: 300, kcal: 520, proteinG: 18)],
                           confidence: .medium, note: "Oil assumed.")

    override func setUpWithError() throws {
        store = try ExtrasStore(db: ExtrasDatabase.inMemory())
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        photos = try PhotoStore(directory: tmp, store: store)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: tmp) }

    func pendingPhoto(edited: Bool = false) throws -> FoodEntry {
        let id = try photos.save(jpeg: sampleJPEG)
        var e = FoodEntry.new(at: Date(), meal: .dinner, method: .photo_ai, status: .pending)
        e.photoId = id
        e.hint = "big plate"
        if edited {
            e.edited = true
            e.items = [EntryItem(name: "my own guess", grams: nil, nutrients: Nutrients(kcal: 700))]
        }
        try store.save(e)
        return e
    }

    func queue(_ p: StubProvider?) -> EstimationQueue {
        EstimationQueue(store: store, photos: photos, provider: { p })
    }

    func test_ended_chatgpt_sign_in_leaves_every_photo_waiting() async throws {
        let first = try pendingPhoto(), second = try pendingPhoto()
        let p = StubProvider([.failure(.signInAgain)])
        let queue = EstimationQueue(store: store, photos: photos, provider: { p })
        await queue.runPending()
        XCTAssertEqual(p.calls, 1, "asking again for the next photo can't help")
        for e in [first, second] {
            let now = try XCTUnwrap(store.entry(id: e.id))
            XCTAssertEqual(now.status, .pending)
            XCTAssertEqual(now.attempts, 0)
        }
    }

    func test_no_provider_keeps_pending_with_hint() async throws {
        let e = try pendingPhoto()
        let n = await queue(nil).runPending()
        XCTAssertEqual(n, 0)
        let after = try XCTUnwrap(store.entry(id: e.id))
        XCTAssertEqual(after.status, .pending)
        XCTAssertEqual(after.error, "Set up an AI provider in Food settings")
        XCTAssertEqual(after.attempts, 0)
    }

    func test_success_keeps_estimate_for_review_with_provenance() async throws {
        let e = try pendingPhoto()
        let p = StubProvider([.success(est)])
        let n = await queue(p).runPending()
        XCTAssertEqual(n, 1)
        let after = try XCTUnwrap(store.entry(id: e.id))
        XCTAssertEqual(after.status, .pending)
        XCTAssertEqual(after.items.map(\.grams), [300])
        XCTAssertTrue(after.items[0].needsFoodMatch)
        XCTAssertEqual(after.totals, .zero)
        XCTAssertEqual(after.aiOriginal, est)
        XCTAssertEqual(after.aiProvider, "chatgpt")
        XCTAssertEqual(after.aiModel, "stub-model")
        XCTAssertEqual(after.method, .photo_ai)
        XCTAssertEqual(after.photoId, e.photoId)
        XCTAssertFalse(try store.confirmPhoto(after))
        XCTAssertEqual(try store.entry(id: e.id)?.status, .pending)
        XCTAssertEqual(try store.dayTotals(on: e.at), DayTotals(logged: .zero, pendingCount: 1))
    }

    func test_estimate_survives_restore_without_counting_copying_or_retrying() async throws {
        let e = try pendingPhoto()
        let p = StubProvider([.success(est), .success(est)])
        await queue(p).runPending()
        let records = try store.dirty(kind: .food_entries)
        let record = try XCTUnwrap(records.first)
        XCTAssertEqual(record.data["status"], .string("pending"))
        XCTAssertNil(record.data["totals"])
        XCTAssertEqual(record.data["items"], .array([]))
        XCTAssertNil(record.data["aiOriginal"])
        if case .object(let review) = record.data["photo_review"], case .array(let items) = review["draftItems"],
           case .object(let item) = items.first {
            XCTAssertEqual(item["unmatched"], .bool(true))
            XCTAssertNil(item["nutrients"])
        } else {
            XCTFail("Expected an unresolved item on the wire")
        }
        try store.markSynced(kind: .food_entries, records: records)
        try store.replaceAll(fromRestore: RestoreSnapshot(foods: [], meals: [], targets: [], entries: records))
        let restored = try XCTUnwrap(store.entry(id: e.id))
        XCTAssertEqual(restored.aiOriginal, est)
        XCTAssertEqual(restored.items.map(\.grams), [300])
        XCTAssertTrue(restored.items[0].needsFoodMatch)
        XCTAssertEqual(restored.totals, .zero)
        XCTAssertEqual(try store.dayTotals(on: e.at), DayTotals(logged: .zero, pendingCount: 1))
        XCTAssertTrue(try store.copyMeal(from: e.at, meal: .dinner, to: e.at).isEmpty)
        XCTAssertTrue(try store.pendingEntries().isEmpty)
        await queue(p).runPending()
        await queue(p).estimate(entryId: e.id)
        XCTAssertEqual(p.calls, 1)
    }

    func test_restore_keeps_identification_without_breaking_an_older_reader() async throws {
        struct PreviousSnapshot: Decodable {
            let food_entries: [Record]
            struct Record: Decodable {
                let data: Meal
            }
            struct Meal: Decodable {
                let items: [Item]
                let status: EntryStatus
                let aiOriginal: Estimate?
                let totals: Nutrients?
            }
            struct Item: Decodable {
                let nutrients: Nutrients
            }
            struct Estimate: Decodable {
                let items: [EstimateItem]
            }
            struct EstimateItem: Decodable {
                let kcal, proteinG, carbsG, fatG, fiberG, caffeineMg, alcoholG: Double
            }
        }

        let pending = try pendingPhoto(), approved = try pendingPhoto()
        let known = try FoodEstimate.parseIdentification(#"""
        {"items":[{"name":"Pasta","grams":300,"search":"pasta cooked"}],"confidence":"high","note":""}
        """#)
        var partial = known
        let unknown = try FoodEstimate.parseIdentification(#"""
        {"items":[{"name":"House sauce","grams":80,"search":""}],"confidence":"low","note":""}
        """#)
        partial.items += unknown.items
        let p = StubProvider([.success(partial), .success(known)], replies: [.success(#"{"picks":[0]}"#), .success(#"{"picks":[0]}"#)])
        let run = queue(p)
        let readyPending = await run.estimate(entryId: pending.id)
        let readyApproved = await run.estimate(entryId: approved.id)
        XCTAssertTrue(readyPending)
        XCTAssertTrue(readyApproved)
        let ready = try XCTUnwrap(store.entry(id: approved.id))
        XCTAssertTrue(try store.confirmPhoto(ready))
        let sent = try store.dirty(kind: .food_entries)
        let snapshot = RestoreSnapshot(foods: [], meals: [], targets: [], entries: sent)
        let wire = try ExtrasCodec.wireEncoder.encode(snapshot)

        let old = try ExtrasCodec.wireDecoder.decode(PreviousSnapshot.self, from: wire)
        let oldPending = try XCTUnwrap(old.food_entries.first { $0.data.status == .pending }?.data)
        let oldLogged = try XCTUnwrap(old.food_entries.first { $0.data.status == .logged }?.data)
        XCTAssertTrue(oldPending.items.isEmpty)
        XCTAssertNil(oldPending.aiOriginal)
        XCTAssertNil(oldPending.totals)
        XCTAssertTrue(oldLogged.aiOriginal?.items.isEmpty == true)
        XCTAssertEqual(oldLogged.items.map(\.nutrients), ready.items.map(\.nutrients))
        XCTAssertEqual(oldLogged.totals, ready.totals)

        let restored = try ExtrasStore(db: ExtrasDatabase.inMemory())
        try restored.replaceAll(fromRestore: ExtrasCodec.wireDecoder.decode(RestoreSnapshot.self, from: wire))
        let pendingAfter = try XCTUnwrap(restored.entry(id: pending.id))
        XCTAssertEqual(pendingAfter.items.count, 2)
        XCTAssertEqual(pendingAfter.items.map(\.needsFoodMatch), [false, true])
        XCTAssertTrue(pendingAfter.needsReview)
        XCTAssertEqual(try restored.entry(id: approved.id)?.aiOriginal, ready.aiOriginal)
        XCTAssertFalse(try restored.confirmPhoto(pendingAfter))
        try restored.save(pendingAfter)
        let replay = try XCTUnwrap(restored.dirty(kind: .food_entries).first)
        let before = try XCTUnwrap(sent.first { $0.id == pending.id })
        XCTAssertEqual(replay.data["photo_review"], before.data["photo_review"])
    }

    func test_confirmation_is_required_even_for_high_confidence_and_cannot_repeat() async throws {
        let e = try pendingPhoto()
        var high = est
        high.confidence = .high
        high.items[0].search = "pasta cooked"
        let table = try XCTUnwrap(FoodMatcher.candidates(for: high.items[0], mine: []).first)
        let p = StubProvider([.success(high)], replies: [.success(#"{"picks":[0]}"#)])
        await queue(p).runPending()
        let draft = try XCTUnwrap(store.entry(id: e.id))
        XCTAssertTrue(draft.needsReview)
        XCTAssertEqual(try store.dayTotals(on: e.at).logged, .zero)
        XCTAssertTrue(try store.confirmPhoto(draft))
        XCTAssertFalse(try store.confirmPhoto(draft))
        try queue(p).retry(entryId: e.id)
        let logged = try XCTUnwrap(store.entry(id: e.id))
        XCTAssertFalse(logged.edited)
        XCTAssertEqual(logged.status, .logged)
        let expected = table.per100.per100(toGrams: 300)
        XCTAssertEqual(try store.dayTotals(on: e.at).logged, expected)
        let record = try XCTUnwrap(store.dirty(kind: .food_entries).first)
        XCTAssertEqual(record.data["totals"], .object(try ExtrasCodec.data(expected)))
    }

    func test_adjusted_portion_keeps_original_estimate_and_logs_only_confirmed_amount() async throws {
        let e = try pendingPhoto()
        var identified = est
        identified.items[0].search = "pasta cooked"
        let table = try XCTUnwrap(FoodMatcher.candidates(for: identified.items[0], mine: []).first)
        await queue(StubProvider([.success(identified)], replies: [.success(#"{"picks":[0]}"#)])).runPending()
        var draft = try XCTUnwrap(store.entry(id: e.id))
        draft.items[0] = try XCTUnwrap(draft.items[0].portion(grams: 150))
        XCTAssertTrue(try store.confirmPhoto(draft))
        let logged = try XCTUnwrap(store.entry(id: e.id))
        XCTAssertEqual(logged.aiOriginal, est)
        XCTAssertTrue(logged.edited)
        XCTAssertEqual(try store.dayTotals(on: e.at).logged, table.per100.per100(toGrams: 150))
    }

    func test_excluding_an_unmatched_food_needs_a_current_draft() async throws {
        let e = try pendingPhoto()
        var estimate = est
        estimate.items[0].search = "pasta cooked"
        let known = try XCTUnwrap(FoodMatcher.candidates(for: estimate.items[0], mine: []).first)
        estimate.items.append(.init(name: "House sauce", grams: 80, kcal: 400))
        let p = StubProvider([.success(estimate)], replies: [.success(#"{"picks":[0]}"#)])
        await queue(p).runPending()

        let draft = try XCTUnwrap(store.entry(id: e.id))
        XCTAssertFalse(draft.canConfirmTableDraft)
        XCTAssertFalse(try store.confirmPhoto(draft, replacing: draft))
        var onlyMatched = draft
        onlyMatched.items.removeLast()
        XCTAssertTrue(onlyMatched.canConfirmTableDraft)

        // A newer estimate or edit wins over a sheet that was already open.
        try store.updateEntry(id: e.id) { $0.note = "Newer revision"; return true }
        XCTAssertFalse(try store.confirmPhoto(onlyMatched, replacing: draft))
        let latest = try XCTUnwrap(store.entry(id: e.id))
        var excluding = latest
        excluding.items.removeLast()
        XCTAssertTrue(try store.confirmPhoto(excluding, replacing: latest))
        XCTAssertEqual(try store.dayTotals(on: e.at).logged, known.per100.per100(toGrams: 300))
    }

    func test_restoring_legacy_photo_sanitizes_pending_and_keeps_logged_nutrients() throws {
        let now = Date()
        var legacy = FoodEntry.new(at: now, meal: .lunch, method: .photo_ai, status: .pending,
                                   items: est.items.map(\.entryItem))
        legacy.aiOriginal = est
        var logged = legacy
        logged.id = UUID().uuidString
        logged.status = .logged
        let records = try [legacy, logged].map {
            try SyncRecord(id: $0.id, updatedAt: now, deleted: false, data: ExtrasCodec.data($0))
        }
        try store.replaceAll(fromRestore: RestoreSnapshot(foods: [], meals: [], targets: [], entries: records))
        let read = try XCTUnwrap(store.entry(id: legacy.id))
        XCTAssertEqual(read.items[0].id, legacy.items[0].id)
        XCTAssertEqual(read.items[0].grams, legacy.items[0].grams)
        XCTAssertTrue(read.items[0].needsFoodMatch)
        XCTAssertFalse(try store.confirmPhoto(read))
        XCTAssertEqual(try store.entry(id: logged.id)?.items, logged.items)
        XCTAssertEqual(try store.dayTotals(on: now), DayTotals(logged: est.totals, pendingCount: 1))
    }

    func test_pre_identifier_draft_can_be_rematched_and_confirmed() throws {
        let photo = try pendingPhoto()
        var old = photo
        old.aiOriginal = est
        old.items = est.items.map(\.entryItem)
        var legacyJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: ExtrasCodec.dbEncoder.encode(old)) as? [String: Any])
        var items = try XCTUnwrap(legacyJSON["items"] as? [[String: Any]])
        items[0].removeValue(forKey: "id")
        legacyJSON["items"] = items
        let blob = String(decoding: try JSONSerialization.data(withJSONObject: legacyJSON), as: UTF8.self)
        try store.db.write { db in
            try db.execute(sql: "UPDATE entry SET json = ? WHERE id = ?", arguments: [blob, photo.id])
        }

        let start = try XCTUnwrap(store.entry(id: photo.id))
        let reread = try XCTUnwrap(store.entry(id: photo.id))
        XCTAssertEqual(start.items.map(\.id), reread.items.map(\.id))
        var rematched = start
        let food = try XCTUnwrap(GenericFoods.shared.search("pasta cooked").first)
        rematched.items[0] = try XCTUnwrap(rematched.items[0].usingFood(food))
        XCTAssertTrue(try store.confirmPhoto(rematched, replacing: start))
    }

    func test_manual_fallback_requires_real_items_and_beats_late_result() async throws {
        var draft = try pendingPhoto()
        XCTAssertFalse(try store.confirmPhoto(draft))
        draft.items = [EntryItem(name: "Soup", grams: nil, nutrients: Nutrients(kcal: -5))]
        XCTAssertFalse(try store.confirmPhoto(draft))
        draft.items[0].nutrients.kcal = 300
        let p = StubProvider([.success(est)])
        p.onCall = { _ in XCTAssertEqual(try? self.store.confirmPhoto(draft), true) }
        await queue(p).runPending()
        let logged = try XCTUnwrap(store.entry(id: draft.id))
        XCTAssertEqual(logged.items, draft.items)
        XCTAssertEqual(try store.dayTotals(on: draft.at).logged.kcal, 300)
    }

    func test_discard_during_estimation_is_final() async throws {
        let e = try pendingPhoto()
        let p = StubProvider([.success(est)])
        p.onCall = { _ in try? self.store.deleteEntry(id: e.id) }
        let count = await queue(p).runPending()
        XCTAssertEqual(count, 0)
        try queue(p).retry(entryId: e.id)
        XCTAssertTrue(try store.entries(on: e.at).isEmpty)
        XCTAssertTrue(try store.pendingEntries().isEmpty)
    }

    func test_discard_stops_malformed_retry_and_later_queued_photo() async throws {
        let first = try pendingPhoto()
        let second = try pendingPhoto()
        let p = StubProvider([.failure(.malformed("bad JSON")), .success(est), .success(est)])
        p.onCall = { _ in
            try? self.store.deleteEntry(id: first.id)
            try? self.store.deleteEntry(id: second.id)
        }
        await queue(p).runPending()
        XCTAssertEqual(p.calls, 1)
        XCTAssertTrue(try store.entries(on: first.at).isEmpty)
    }

    func test_manual_fallback_on_refusal_clears_error_and_stays_logged() async throws {
        let e = try pendingPhoto()
        let p = StubProvider([.failure(.refused("No food found"))])
        await queue(p).runPending()
        var draft = try XCTUnwrap(store.entry(id: e.id))
        XCTAssertEqual(draft.status, .failed)
        draft.items = [EntryItem(name: "Sandwich", grams: nil, nutrients: Nutrients(kcal: 350))]
        XCTAssertTrue(try store.confirmPhoto(draft))
        let logged = try XCTUnwrap(store.entry(id: e.id))
        XCTAssertNil(logged.error)
        XCTAssertEqual(logged.status, .logged)
        XCTAssertEqual(try store.dayTotals(on: e.at).logged.kcal, 350)
    }

    func test_malformed_retried_once_then_pending() async throws {
        let e = try pendingPhoto()
        let p = StubProvider([.failure(.malformed("x")), .failure(.malformed("y"))])
        _ = await queue(p).runPending()
        XCTAssertEqual(p.calls, 2)
        let after = try XCTUnwrap(store.entry(id: e.id))
        XCTAssertEqual(after.status, .pending)
        XCTAssertEqual(after.attempts, 1)
        XCTAssertNotNil(after.error)
    }

    func test_malformed_then_ok_on_retry() async throws {
        let e = try pendingPhoto()
        let p = StubProvider([.failure(.malformed("x")), .success(est)])
        let ran = await queue(p).runPending()
        XCTAssertEqual(ran, 1)
        XCTAssertEqual(try store.entry(id: e.id)?.status, .pending)
    }

    func test_rate_limited_stays_pending() async throws {
        let e = try pendingPhoto()
        _ = await queue(StubProvider([.failure(.rateLimited)])).runPending()
        let after = try XCTUnwrap(store.entry(id: e.id))
        XCTAssertEqual(after.status, .pending)
        XCTAssertEqual(after.attempts, 1)
        XCTAssertEqual(after.error, ProviderError.rateLimited.stored)
    }

    func test_refusal_marks_failed() async throws {
        let e = try pendingPhoto()
        _ = await queue(StubProvider([.failure(.refused("No food found in the photo."))])).runPending()
        let after = try XCTUnwrap(store.entry(id: e.id))
        XCTAssertEqual(after.status, .failed)
        XCTAssertTrue(after.error?.contains("Tap to retry") == true)
        XCTAssertEqual(try store.dayTotals(on: Date()).pendingCount, 1)
    }

    func test_edited_entry_not_overwritten() async throws {
        let e = try pendingPhoto(edited: true)
        _ = await queue(StubProvider([.success(est)])).runPending()
        let after = try XCTUnwrap(store.entry(id: e.id))
        XCTAssertEqual(after.totals.kcal, 700)
        XCTAssertEqual(after.aiOriginal, est)
    }

    func test_gives_up_after_max_attempts_until_retry() async throws {
        var e = try pendingPhoto()
        e.attempts = EstimationQueue.maxAttempts
        try store.save(e)
        let p = StubProvider([.success(est)])
        let ran = await queue(p).runPending()
        XCTAssertEqual(ran, 0)
        XCTAssertEqual(p.calls, 0)
        try queue(p).retry(entryId: e.id)
        let ranAfterRetry = await queue(p).runPending()
        XCTAssertEqual(ranAfterRetry, 1)
    }

    func test_offline_stops_the_run() async throws {
        _ = try pendingPhoto(); _ = try pendingPhoto()
        let p = StubProvider([.failure(.offline), .success(est)])
        let ran = await queue(p).runPending()
        XCTAssertEqual(ran, 0)
        XCTAssertEqual(p.calls, 1)
    }

    func test_photo_store_round_trip_and_upload_list() throws {
        let id = try photos.save(jpeg: sampleJPEG)
        XCTAssertEqual(photos.data(id: id), sampleJPEG)
        XCTAssertEqual(try store.photosToUpload(), [id])
        try store.markPhotoUploaded(id: id)
        XCTAssertEqual(try store.photosToUpload(), [])
        XCTAssertNotNil(id.range(of: #"^[A-Za-z0-9_-]{1,100}$"#, options: .regularExpression))
    }
}
