import XCTest

@testable import JavascriptBridgeKit

final class WireTests: XCTestCase {
    private struct Fixture: Decodable {
        let raw: String?
        let units: [UInt16]?
        let normalized: String?
        let error: String?
        func parse() throws -> JSONValue {
            if let units {
                return try Wire.parse(Wire.webKitText(NSString(characters: units, length: units.count)))
            }
            return try Wire.parse(XCTUnwrap(raw))
        }
    }
    func testRawFixtures() throws {
        #if SWIFT_PACKAGE
            let bundle = Bundle.module
        #else
            let bundle = Bundle(for: Self.self)
        #endif
        let url = try XCTUnwrap(bundle.url(forResource: "v1", withExtension: "json"))
        for item in try JSONDecoder().decode([Fixture].self, from: Data(contentsOf: url)) {
            if let error = item.error {
                XCTAssertThrowsError(try item.parse()) { XCTAssertEqual(($0 as? BridgeError)?.rawCode, error) }
            } else {
                XCTAssertEqual(try item.parse(), try Wire.parse(XCTUnwrap(item.normalized)))
            }
        }
    }
    func testNonfiniteLocalValuesAndRawNaN() throws {
        struct Box<Value: Codable>: Codable { let number: Value }
        func invalid<T: Encodable>(_ value: T) {
            XCTAssertThrowsError(try Wire.payload(value)) {
                XCTAssertEqual(($0 as? BridgeError)?.code, .invalidPayload)
            }
        }
        invalid(Decimal.nan)
        invalid(Double.nan)
        invalid(Box(number: Decimal.nan))
        invalid(Box(number: Double.nan))
        XCTAssertThrowsError(try Wire.parse("NaN")) { XCTAssertEqual(($0 as? BridgeError)?.code, .invalidMessage) }
        XCTAssertEqual(
            try Wire.payload(Box(number: Decimal(string: "1.234567890123456789")!))["number"],
            .number(1.2345678901234567))
    }
    func testErrorUTF8Budgets() throws {
        let code = String(repeating: "错", count: 32)
        let message = String(repeating: "错", count: 85) + "a"
        for (raw, text, valid) in [
            (code, message, true), (code + "a", message, false), (code, message + "a", false),
            ("future", String(repeating: "a", count: 100), true),
            ("future", String(repeating: "错", count: 100), false), ("", "", false),
        ] {
            let reply = try Wire.envelope([
                "ok": .bool(false), "error": .object(["code": .string(raw), "message": .string(text)]),
            ])
            XCTAssertThrowsError(try Wire.result(reply)) {
                XCTAssertEqual(($0 as? BridgeError)?.rawCode, valid ? raw : "invalidMessage")
            }
        }
    }
    func testBudgetsAndCodable() throws {
        let limit = "\"" + String(repeating: "a", count: 65534) + "\""
        XCTAssertNoThrow(try Wire.parse(limit))
        XCTAssertThrowsError(try Wire.parse(limit + " "))
        let nested = String(repeating: "[", count: 32) + "0" + String(repeating: "]", count: 32)
        XCTAssertNoThrow(try Wire.parse(nested))
        XCTAssertThrowsError(try Wire.parse("[" + nested + "]"))
        XCTAssertThrowsError(try Wire.payload(UInt64.max))
        XCTAssertThrowsError(try Wire.payload(Double.nan)) {
            XCTAssertEqual(($0 as? BridgeError)?.code, .invalidPayload)
        }
        XCTAssertEqual(try Wire.decode(Double.self, Wire.parse("5e-324")), Double.leastNonzeroMagnitude)
        XCTAssertEqual(try Wire.payload(Decimal(string: "1.234567890123456789")!), .number(1.2345678901234567))
        XCTAssertEqual(try Wire.payload(Date(timeIntervalSince1970: 0)), .string("1970-01-01T00:00:00Z"))
        XCTAssertEqual(try Wire.payload(Data([1, 2, 3])), .string("AQID"))
        XCTAssertEqual(try Wire.payload(BridgeNull()), .null)
        XCTAssertThrowsError(try Wire.decode(BridgeNull.self, .bool(false)))
        XCTAssertThrowsError(try Wire.result(#"{"v":1,"ok":true}"#))
        XCTAssertThrowsError(try Wire.result(#"{"v":2,"ok":true,"value":null}"#)) {
            XCTAssertEqual(($0 as? BridgeError)?.code, .unsupportedVersion)
        }
        XCTAssertThrowsError(try Wire.result(#"{"v":1,"ok":false,"error":{"code":"future","message":"future"}}"#)) {
            XCTAssertEqual(($0 as? BridgeError)?.rawCode, "future")
        }
    }
    func testOriginsAndNames() throws {
        XCTAssertEqual(try BridgeOrigin("HTTPS://DEMO.invalid:443/").serialized, "https://demo.invalid")
        XCTAssertEqual(try BridgeOrigin("https://demo.invalid:8443").serialized, "https://demo.invalid:8443")
        for origin in ["https://xn--bcher-kva.example", "https://xn--bcher-kva.example:8443"] {
            XCTAssertEqual(try BridgeOrigin(origin).serialized, origin)
            XCTAssertEqual(BridgeOrigin.from(URL(string: origin + "/path?q=1"))?.serialized, origin)
        }
        for url in [
            "https://demo.invalid:0", "blob:https://demo.invalid", "https://demo.invalid.", "http://demo.invalid",
            "data:,x", "file:///x", "about:blank", "https://me@demo.invalid", "https://*.invalid",
            "https://demo.invalid?", "https://demo.invalid/a", "https://127.1",
        ] {
            XCTAssertThrowsError(try BridgeOrigin(url), url)
        }
        XCTAssertTrue(Syntax.validName("web.readValue"))
        for name in ["bridge.test", "a", ".bad", "x.B", "x.a\n", "x.中文"] { XCTAssertFalse(Syntax.validName(name)) }
    }
    @MainActor func testPhysicalTokensAndIsolation() throws {
        let old = TransportSlots()
        let tokens = try (0..<32).map { _ in try old.acquire(.business) }
        XCTAssertThrowsError(try old.acquire(.business))
        let handshake = try old.acquire(.handshake)
        _ = try old.acquire(.control)
        XCTAssertThrowsError(try old.acquire(.handshake))
        XCTAssertThrowsError(try old.acquire(.control))
        let fresh = TransportSlots()
        _ = try fresh.acquire(.handshake)
        old.release(.handshake, handshake)
        XCTAssertThrowsError(try fresh.acquire(.handshake))
        old.release(.business, tokens[0])
        _ = try old.acquire(.business)
        old.release(.business, tokens[0])
        XCTAssertThrowsError(try old.acquire(.business))
    }
    @MainActor func testExpiredExecutionBeforeTimerGetsScheduled() throws {
        var reply: Result<String, BridgeError>?
        let gate = ReplyGate { reply = $0 }
        let record = Execution(gate: gate)
        gate.arm(20_000_000) { XCTFail("业务开始时应先按绝对期限结算") }
        Thread.sleep(forTimeInterval: 0.05)
        XCTAssertFalse(record.begin())
        let wire = try XCTUnwrap(reply).get()
        XCTAssertThrowsError(try Wire.result(wire)) { XCTAssertEqual(($0 as? BridgeError)?.code, .timedOut) }
    }
}
