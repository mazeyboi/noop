import XCTest
@testable import NOOPExtras

final class ProviderTests: XCTestCase {
    let b64 = sampleJPEG.base64EncodedString()

    // MARK: shared behaviour

    func test_http_status_mapping() {
        for (code, expected) in [(401, ProviderError.auth(401)), (403, .auth(403)), (429, .rateLimited),
                                 (503, .server(503)), (404, .badRequest("model: not found"))] {
            XCTAssertEqual(ProviderError.from(status: code, body: fixture("error_body.json")), expected)
        }
    }

    func test_url_error_mapping() {
        for (err, expected) in [(URLError(.timedOut), ProviderError.timeout),
                                (URLError(.notConnectedToInternet), .offline),
                                (URLError(.cannotFindHost), .offline)] {
            XCTAssertEqual(ProviderError.from(urlError: err), expected)
        }
    }

    func test_retryable_classification() {
        XCTAssertTrue(ProviderError.offline.isRetryable)
        XCTAssertTrue(ProviderError.rateLimited.isRetryable)
        XCTAssertTrue(ProviderError.server(502).isRetryable)
        XCTAssertTrue(ProviderError.malformed("x").isRetryable)
        XCTAssertFalse(ProviderError.refused("x").isRetryable)
        XCTAssertFalse(ProviderError.auth(401).isRetryable)
        XCTAssertFalse(ProviderError.badRequest("x").isRetryable)
    }

    func test_parses_fenced_json_and_recomputes_totals() throws {
        let text = """
        Here you go:
        ```json
        {"items":[{"name":"Pasta","grams":250,"kcal":400,"protein_g":14,"carbs_g":66,"fat_g":"9"},
                  {"name":"Parmesan","grams":10,"kcal":40,"protein_g":4,"carbs_g":0,"fat_g":3}],
         "total":{"kcal":9999},"confidence":"HIGH","note":null}
        ```
        """
        let est = try FoodEstimate.parse(text)
        XCTAssertEqual(est.totals.kcal, 440)
        XCTAssertEqual(est.items[0].carbsG, 66)
        XCTAssertEqual(est.items[0].fatG, 9)
        XCTAssertEqual(est.confidence, .high)
        XCTAssertEqual(est.note, "")
    }

    func test_parse_camel_case_and_unknown_confidence() throws {
        let est = try FoodEstimate.parse(#"{"items":[{"name":"Apple","grams":150,"kcal":78,"proteinG":0.4,"carbsG":19,"fatG":0}],"confidence":"unsure","note":"ok"}"#)
        XCTAssertEqual(est.items[0].proteinG, 0.4)
        XCTAssertEqual(est.confidence, .low)
    }

    func test_invalid_item_rejects_the_whole_estimate_instead_of_silently_counting_part() throws {
        let good: [String: Any] = ["name": "Soup", "grams": 250, "kcal": 160,
                                   "protein_g": 8, "carbs_g": 14, "fat_g": 8]
        for (key, value): (String, Any?) in [
            ("name", " "), ("grams", 0), ("grams", 1e100), ("kcal", -1), ("kcal", "nan"),
            ("kcal", "inf"), ("kcal", true), ("kcal", 5000), ("protein_g", "oops"),
            ("protein_g", 500), ("carbs_g", NSNull()), ("fat_g", nil), ("caffeine_mg", -2)
        ] {
            var bad = good
            bad[key] = value
            let data = try JSONSerialization.data(withJSONObject: ["items": [good, bad]])
            XCTAssertThrowsError(try FoodEstimate.parse(String(decoding: data, as: UTF8.self)), key)
        }
    }

    func test_zero_calorie_drink_is_valid_but_missing_confidence_stays_low() throws {
        let est = try FoodEstimate.parse(#"{"items":[{"name":"Water","grams":250,"kcal":0,"protein_g":0,"carbs_g":0,"fat_g":0}],"note":"One glass."}"#)
        XCTAssertEqual(est.totals, .zero)
        XCTAssertEqual(est.confidence, .low)
        XCTAssertEqual(est.note, "One glass.")
    }

    func test_parse_garbage_is_malformed() {
        XCTAssertThrowsError(try FoodEstimate.parse("I think it's a sandwich")) {
            XCTAssertEqual($0 as? ProviderError, .malformed("no JSON object in the reply"))
        }
    }

    func test_parse_no_items_is_refusal() {
        XCTAssertThrowsError(try FoodEstimate.parse(#"{"items":[],"confidence":"low","note":"That's a cat."}"#)) {
            XCTAssertEqual($0 as? ProviderError, .refused("No food found in the photo. That's a cat."))
        }
    }

    func test_factory_makes_the_chatgpt_provider_only_when_signed_in() {
        let secrets = MemorySecretStore(), t = FakeTransport()
        let auth = ChatGPTAuth(secrets: secrets, transport: t)
        XCTAssertNil(ProviderFactory.make(settings: nil, secrets: secrets, transport: t))
        XCTAssertNil(ProviderFactory.make(settings: .chatGPT, secrets: secrets, transport: t, chatGPT: auth))
    }

    func test_no_default_provider() {
        XCTAssertNil(ProviderSettings.load(from: nil))
    }

    func test_only_chatgpt_is_a_provider() {
        XCTAssertEqual(ProviderKind.allCases, [.chatgpt])
        // An old setting for a removed provider reads as "not set up".
        XCTAssertNil(ProviderSettings.load(from: #"{"kind":"anthropic","model":"m"}"#))
        XCTAssertNotNil(ProviderSettings.load(from: ProviderSettings.chatGPT.json))
    }
}
